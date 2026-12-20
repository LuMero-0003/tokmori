import 'dart:convert';
import 'dart:io';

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
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/opencode_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/balance_strip.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'support/temp_tree.dart';

/// A marker that must never show up anywhere but the request header.
const marker = 'oc_sk_MARKER0123456789abcdef';

/// Reversible but not plain: the marker never appears in the file.
class _XorCodec implements SecretCodec {
  bool broken = false;
  @override
  Uint8List? protect(Uint8List plain) =>
      Uint8List.fromList([for (final b in plain) b ^ 0x5a]);
  @override
  Uint8List? unprotect(Uint8List sealed) =>
      broken ? null : Uint8List.fromList([for (final b in sealed) b ^ 0x5a]);
}

String usageBody() => jsonEncode({
  'usage': {
    'rolling': {
      'status': 'ok',
      'percent': 42,
      'resetsAt': '2026-12-18T15:00:00Z',
    },
  },
});

/// The app's Windows fonts, so line wrapping is as on screen (the test
/// font is much wider). False where they are missing.
Future<bool> loadWindowsFonts() async {
  const w = r'C:\Windows\Fonts\';
  final files = {
    'Roboto': ['${w}segoeui.ttf', '${w}segoeuib.ttf'],
    'Segoe UI': ['${w}segoeui.ttf', '${w}segoeuib.ttf'],
    'Malgun Gothic': ['${w}malgun.ttf', '${w}malgunbd.ttf'],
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
  late Directory dir;
  var realFonts = false;
  setUpAll(() async => realFonts = await loadWindowsFonts());
  setUp(() => dir = Directory.systemTemp.createTempSync('tokmori_oc_'));
  tearDown(() => deleteTempTree(dir));

  group('provider meta and copy', () {
    test('names, letter, experimental, off by default', () {
      expect(providerName(ProviderId.opencodeGo), 'OpenCode');
      expect(providerFullName(ProviderId.opencodeGo), 'OpenCode Go');
      expect(providerInitial(ProviderId.opencodeGo), 'O');
      expect(isExperimentalProvider(ProviderId.opencodeGo), isTrue);
      expect(isBalanceProvider(ProviderId.opencodeGo), isFalse);
      expect(const Settings().enabled, isNot(contains(ProviderId.opencodeGo)));
      expect(firstRunProbed, isNot(contains(ProviderId.opencodeGo)));
    });

    test('every state has its own calm copy', () {
      ProviderSnapshot s(SnapshotStatus st, [String? m]) => ProviderSnapshot(
        provider: ProviderId.opencodeGo,
        windows: const [],
        fetchedAt: fixedNow,
        status: st,
        message: m,
      );
      String title(ProviderSnapshot x) => statusCopy(x, fixedNow)!.title;
      expect(
        title(s(SnapshotStatus.needsLogin, openCodeGoNoKeyMessage)),
        '키가 필요해요',
      );
      expect(
        title(s(SnapshotStatus.needsLogin, openCodeGoReenterMessage)),
        '키를 다시 입력해 주세요',
      );
      expect(
        title(s(SnapshotStatus.needsLogin, openCodeGoNotSubscribedMessage)),
        'Go 구독이 필요해요',
      );
      expect(title(s(SnapshotStatus.rejected)), '키가 거절됐어요');
      expect(
        statusCopy(
          s(SnapshotStatus.stale, openCodeGoRetryMessage),
          fixedNow,
        )!.detail,
        '잠시 후 다시 시도해요',
      );
      final c = statusCopy(
        ocSnap(status: SnapshotStatus.stale, message: openCodeGoRetryMessage),
        fixedNow,
      )!;
      expect(c.title, '이전 값 · 3분 전 갱신');
      expect(c.detail, '잠시 후 다시 시도해요');
    });

    test('settings label: never asked while off', () {
      expect(
        connectionLabel(ProviderId.opencodeGo, null, on: false),
        '개인 키를 입력하면 연결돼요',
      );
      expect(
        connectionLabel(
          ProviderId.opencodeGo,
          null,
          on: false,
          saved: SavedKey.saved,
        ),
        '키가 저장돼 있어요',
      );
      expect(
        connectionLabel(
          ProviderId.opencodeGo,
          null,
          on: false,
          saved: SavedKey.unreadable,
        ),
        '키를 다시 입력해 주세요',
      );
      expect(connectionLabel(ProviderId.opencodeGo, ocSnap()), '연결됨');
      expect(
        connectionLabel(
          ProviderId.opencodeGo,
          ProviderSnapshot(
            provider: ProviderId.opencodeGo,
            windows: const [],
            fetchedAt: fixedNow,
            status: SnapshotStatus.needsLogin,
            message: openCodeGoNotSubscribedMessage,
          ),
        ),
        'Go 구독이 필요해요',
      );
    });

    test('monthly windows are known; 5시간 outer, 주간 inner, 월간 row', () {
      expect(safeWindow('30d').label, '월간');
      final sel = selectRings(ocSnap().windows);
      expect(sel.outer!.id, '5h');
      expect(sel.inner!.id, '7d');
      expect(sel.extras.single.id, '30d');
    });
  });

  group('key storage', () {
    test('a real DPAPI round trip; other entropy cannot open it', () {
      if (!Platform.isWindows) return;
      final plain = Uint8List.fromList(utf8.encode(marker));
      final sealed = DpapiCodec('tokmori-test-a').protect(plain)!;
      expect(
        latin1.decode(sealed, allowInvalid: true),
        isNot(contains('MARKER')),
      );
      expect(
        utf8.decode(DpapiCodec('tokmori-test-a').unprotect(sealed)!),
        marker,
      );
      expect(DpapiCodec('tokmori-test-b').unprotect(sealed), isNull);
      expect(DpapiCodec('tokmori-test-a').unprotect(Uint8List(8)), isNull);
    });

    test('the file holds no plaintext; damage reads as unreadable', () {
      final SecretCodec codec = Platform.isWindows
          ? DpapiCodec('tokmori-test-a')
          : _XorCodec();
      final f = SecretFile(dir: dir.path, name: 'opencode-go', codec: codec);
      expect(f.read().state, SavedKey.none);
      expect(f.write(marker), isTrue);
      expect(File(f.path!).readAsStringSync(), isNot(contains('MARKER')));
      (String?, SavedKey) read() => (f.read().value, f.read().state);
      expect(read(), (marker, SavedKey.saved));
      File(f.path!).writeAsStringSync('not base64 !!');
      expect(read(), (null, SavedKey.unreadable));
      File(f.path!).writeAsStringSync(base64.encode([1, 2, 3]));
      expect(read(), (null, SavedKey.unreadable));
      expect(f.delete(), isTrue);
      expect(File(f.path!).existsSync(), isFalse);
      expect(f.read().state, SavedKey.none);
    });

    test('no folder: nothing is kept (tests never touch the real one)', () {
      final f = SecretFile(dir: null, name: 'x', codec: _XorCodec());
      expect(f.write(marker), isFalse);
      expect(f.read().state, SavedKey.none);
      expect(f.exists, isFalse);
    });

    test('saved key first, then the variable; unreadable falls back', () async {
      final codec = _XorCodec();
      final f = SecretFile(dir: dir.path, name: 'k', codec: codec);
      var flagged = 0;
      final keys = AppOpenCodeKeys(
        file: f,
        env: {openCodeGoKeyVariable: ' env-key '},
        onUnreadable: () => flagged++,
      );
      expect((await keys.lookupKey()).key, 'env-key');
      f.write(marker);
      expect((await keys.lookupKey()).key, marker);
      codec.broken = true;
      final fallback = await keys.lookupKey();
      expect((fallback.key, fallback.unreadable), ('env-key', false));
      expect(flagged, 1);
      final noEnv = AppOpenCodeKeys(file: f, env: const {});
      final none = await noEnv.lookupKey();
      expect((none.key, none.unreadable), (null, true));
      final stopped = await keys.lookupKey(proceed: () => false);
      expect((stopped.key, stopped.unreadable), (null, false));
    });

    test('off, save and delete each invalidate the consent ticket (the poller '
        'side: opencode_review_test)', () async {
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
      final gate = c.read(openCodeGoConsentProvider);
      expect(gate.allowed, isFalse);
      Future<void> setOn(bool on) => c
          .read(settingsProvider.notifier)
          .update(
            (s) => s.copyWith(
              enabled: on
                  ? {...s.enabled, ProviderId.opencodeGo}
                  : ({...s.enabled}..remove(ProviderId.opencodeGo)),
            ),
          );
      await setOn(true);
      expect(gate.allowed, isTrue);
      final first = gate.take()!;
      expect(c.read(openCodeKeyProvider.notifier).save(marker), isTrue);
      expect(first.valid, isFalse);
      expect(gate.allowed, isTrue);
      final second = gate.take()!;
      expect(c.read(openCodeKeyProvider.notifier).delete(), isTrue);
      expect(second.valid, isFalse);
      expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
      final third = gate.take()!;
      await setOn(false);
      expect(third.valid, isFalse);
      expect(gate.take(), isNull);
      expect(prefs.getString(settingsKey), isNot(contains('MARKER')));
    });
  });

  Future<ProviderContainer> pumpIn(
    WidgetTester t,
    Widget child, {
    Map<ProviderId, ProviderSnapshot>? snaps,
    Size size = const Size(900, 560),
    Settings settings = const Settings(),
    http.Client? client,
    double dpr = 1,
  }) async {
    t.view.physicalSize = size * dpr;
    t.view.devicePixelRatio = dpr;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, settings);
    final shown =
        snaps ??
        {
          ...allSnaps(),
          ProviderId.deepseek: dsSnap(),
          ProviderId.opencodeGo: ocSnap(),
        };
    final collectors = <UsageCollector>[
      for (final s in shown.values) FakeCollector(s),
    ];
    final poller = UsagePoller(collectors: collectors, initial: shown);
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          collectorsProvider.overrideWithValue(collectors),
          snapshotsProvider.overrideWith((ref) => Stream.value(shown)),
          clockProvider.overrideWithValue(() => fixedNow),
          deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
          secretsDirProvider.overrideWithValue(dir.path),
          secretCodecProvider.overrideWithValue(_XorCodec()),
          environmentProvider.overrideWithValue(const {}),
          userAgentProvider.overrideWithValue('tokenmori/test'),
          if (client != null) httpClientProvider.overrideWithValue(client),
        ],
        child: MaterialApp(theme: tokTheme(Brightness.light), home: child),
      ),
    );
    await t.pump(const Duration(seconds: 2));
    return ProviderScope.containerOf(t.element(find.byWidget(child)));
  }

  // Four ring cards (OpenCode on) and the DeepSeek strip: no overflow, the
  // strip in view, one row of four from 880 wide.
  for (final size in const [
    Size(900, 560),
    Size(640, 420),
    Size(1600, 900),
    Size(2560, 1440),
  ]) {
    testWidgets('dashboard with readable values: four rings and the strip '
        'at $size (error states: opencode_review_test)', (t) async {
      await pumpIn(
        t,
        const DashboardPage(providers: ProviderId.values),
        size: size,
      );
      // The ring size follows the values once they are in: let it settle.
      await t.pump(const Duration(seconds: 2));
      expect(t.takeException(), isNull, reason: 'no overflow');
      expect(find.byType(ProviderCard), findsNWidgets(4));
      final view = Offset.zero & size;
      final strip = t.getRect(find.byType(BalanceStrip));
      expect(view.contains(strip.topLeft), isTrue, reason: '$strip');
      expect(view.contains(strip.bottomRight - const Offset(1, 1)), isTrue);
      final area = t.getRect(find.byType(SingleChildScrollView).first);
      expect(area.bottom, lessThanOrEqualTo(strip.top));
      final cards = [
        for (var i = 0; i < 4; i++) t.getRect(find.byType(ProviderCard).at(i)),
      ];
      for (var i = 0; i < 4; i++) {
        for (var j = i + 1; j < 4; j++) {
          expect(cards[i].overlaps(cards[j]), isFalse);
        }
      }
      final columns = cardColumns(size.width, 4);
      expect(columns, size.width >= 880 ? 4 : 2);
      if (columns == 4 && realFonts) {
        // One row, all of every card in view: narrow cards (their reset
        // times wrap under the names) get smaller rings instead.
        for (final r in cards) {
          expect(r.top, closeTo(cards.first.top, 0.5));
          expect(r.top, greaterThanOrEqualTo(area.top - 0.5));
          expect(r.bottom, lessThanOrEqualTo(area.bottom + 0.5));
        }
      }
      expect(
        find.textContaining('OpenCode', findRichText: true),
        findsOneWidget,
      );
      // A narrow card leaves its "실험적" label to the tooltip.
      expect(
        find.text('실험적'),
        findsNWidgets(
          cardColumns(size.width, 4) == 4 && size.width < 1100 ? 1 : 2,
        ),
      );
    });
  }

  test('four cards: one row of four or two by two, never three and one', () {
    expect(cardColumns(900, 4), 4);
    expect(cardColumns(800, 4), 2);
    expect(cardColumns(600, 4), 2);
    expect(cardColumns(500, 4), 1);
    expect(cardColumns(900, 3), 3);
    expect(cardColumns(800, 3), 3);
  });

  testWidgets('widget: five services fit at the default size', (t) async {
    await pumpIn(
      t,
      const WidgetPage(providers: ProviderId.values, mori: SizedBox.expand()),
      size: const Size(320, 120),
    );
    expect(t.takeException(), isNull);
    expect(find.text('O'), findsOneWidget);
    final rings = t.getRect(find.byKey(const ValueKey('widget-rings')));
    final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
    expect(rings.right, lessThanOrEqualTo(clock.left + 0.5));
    expect(rings.left, greaterThanOrEqualTo(4 + 8 + 60.0 - 0.5));
    for (final id in ProviderId.values) {
      final tile = t.getRect(find.byKey(ValueKey(id)));
      expect(rings.inflate(0.5).contains(tile.topLeft), isTrue, reason: '$id');
      expect(
        rings.inflate(0.5).contains(tile.bottomRight),
        isTrue,
        reason: '$id',
      );
    }
  });

  testWidgets('widget: five services at 2x text', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpIn(
      t,
      const WidgetPage(providers: ProviderId.values, mori: SizedBox.expand()),
      size: const Size(320, 120),
    );
    expect(t.takeException(), isNull);
  });

  group('settings', () {
    testWidgets('provider rows: the icon at the card title size (2x at 150 %), '
        'centred on the name', (t) async {
      await pumpIn(
        t,
        const SettingsPage(),
        size: const Size(900, 1800),
        snaps: allSnaps(),
        dpr: 1.5,
      );
      for (final id in ProviderId.values) {
        final icon = find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is ProviderIcon && w.provider == id,
          ),
          matching: find.byType(Image),
        );
        final rect = t.getRect(icon);
        expect(rect.width * 1.5, closeTo(32, 1e-6), reason: '$id');
        // The name in the icon's own row (the diagnostics list it too).
        final row = find.ancestor(of: icon, matching: find.byType(Row)).first;
        final name = t.getRect(
          find.descendant(of: row, matching: find.text(providerName(id))),
        );
        expect(rect.center.dy, closeTo(name.center.dy, 1), reason: '$id');
      }
    });

    testWidgets('off: a key hint and [키 입력]; on: the read notice', (t) async {
      final c = await pumpIn(
        t,
        const SettingsPage(),
        size: const Size(900, 1800),
        snaps: allSnaps(),
      );
      expect(find.text('개인 키를 입력하면 연결돼요'), findsOneWidget);
      expect(find.text('키 입력'), findsOneWidget);
      expect(find.text(openCodeOnNote), findsNothing);
      await t.tap(find.byKey(const ValueKey('switch-opencodeGo')));
      await t.pumpAndSettle();
      // Turning on asks nothing: it is the consent, said in one line.
      expect(find.byType(OpenCodeKeyDialog), findsNothing);
      expect(c.read(settingsProvider).enabled, contains(ProviderId.opencodeGo));
      expect(find.text(openCodeOnNote), findsOneWidget);
    });

    Future<void> enterKey(WidgetTester t, String key) async {
      await t.tap(find.text('키 입력'));
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('opencode-key-field'));
      final w = t.widget<TextField>(field);
      expect(w.obscureText, isTrue);
      expect(w.enableSuggestions, isFalse);
      expect(w.autocorrect, isFalse);
      expect(w.enableIMEPersonalizedLearning, isFalse);
      await t.enterText(field, key);
      await t.tap(find.text('확인하고 저장'));
      await t.pumpAndSettle();
    }

    void noMarkerAnywhere(ProviderContainer c) {
      expect(find.textContaining('MARKER'), findsNothing);
      expect(
        c.read(sharedPrefsProvider).getString(settingsKey),
        isNot(contains('MARKER')),
      );
      for (final f in dir.listSync(recursive: true).whereType<File>()) {
        expect(f.readAsStringSync(), isNot(contains('MARKER')));
      }
    }

    for (final (code, text, keep) in [
      (401, '키가 거절됐어요', false),
      (403, 'Go 구독이 필요해요', true),
      (503, '확인하지 못했어요', true),
    ]) {
      testWidgets('a check answered $code: "$text", kept only on request', (
        t,
      ) async {
        final sent = <http.Request>[];
        final c = await pumpIn(
          t,
          const SettingsPage(),
          size: const Size(900, 1800),
          snaps: allSnaps(),
          client: MockClient((r) async {
            sent.add(r);
            return http.Response('{"error":"$marker"}', code);
          }),
        );
        await enterKey(t, marker);
        expect(sent.single.url.toString(), openCodeGoUsageUrl);
        expect(sent.single.headers['Authorization'], 'Bearer $marker');
        expect(sent.single.headers['User-Agent'], 'tokenmori/test');
        expect(find.textContaining(text), findsOneWidget);
        expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
        expect(find.text('그래도 저장'), keep ? findsOneWidget : findsNothing);
        if (keep) {
          await t.tap(find.text('그래도 저장'));
          await t.pumpAndSettle();
          expect(c.read(openCodeKeyProvider).saved, SavedKey.saved);
          expect(
            c.read(settingsProvider).enabled,
            contains(ProviderId.opencodeGo),
          );
          expect(find.text('바꾸기'), findsOneWidget);
          expect(find.text('지우기'), findsOneWidget);
        } else {
          await t.tap(find.text('취소'));
          await t.pumpAndSettle();
          expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
        }
        noMarkerAnywhere(c);
      });
    }

    testWidgets('dialog: a working key is saved and turns the service on '
        '(the polls: opencode_review_test)', (t) async {
      final c = await pumpIn(
        t,
        const SettingsPage(),
        size: const Size(900, 1800),
        snaps: allSnaps(),
        client: MockClient((r) async => http.Response(usageBody(), 200)),
      );
      await enterKey(t, '  $marker  ');
      expect(find.byType(OpenCodeKeyDialog), findsNothing);
      expect(c.read(openCodeKeyProvider).saved, SavedKey.saved);
      expect(c.read(settingsProvider).enabled, contains(ProviderId.opencodeGo));
      final file = c.read(openCodeKeyFileProvider);
      expect(file.read().value, marker);
      noMarkerAnywhere(c);

      // 지우기 asks first, then removes the file.
      await t.tap(find.text('지우기'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, '지우기'));
      await t.pumpAndSettle();
      expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
      expect(File(file.path!).existsSync(), isFalse);
    });

    testWidgets('a malformed key is not sent', (t) async {
      var sent = 0;
      await pumpIn(
        t,
        const SettingsPage(),
        size: const Size(900, 1800),
        snaps: allSnaps(),
        client: MockClient((r) async {
          sent++;
          return http.Response(usageBody(), 200);
        }),
      );
      await enterKey(t, 'oc_sk_with space');
      expect(sent, 0);
      expect(find.textContaining('키 형식을 확인해 주세요'), findsOneWidget);
    });
  });
}
