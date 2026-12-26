// The home-screen widget's model, and the test vectors that hold its
// Kotlin rules (WidgetRules.kt) to the app's.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/mobile/home_widget_host.dart' show homeWidgets;
import 'package:tokmori/mobile/phone_copy.dart';
import 'package:tokmori/mobile/phone_mori.dart';
import 'package:tokmori/mobile/phone_state.dart';
import 'package:tokmori/mobile/phone_widget.dart';
import 'package:tokmori/settings.dart' show WidgetPeriod;
import 'package:tokmori/shared/mori_sprites.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/widget_reset.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

SyncPayload payload(List<ProviderSnapshot> snaps) =>
    SyncPayload.of(snaps, uploadedAt: fixedNow);

void main() {
  Map<String, Object> model(
    PhoneContent content, {
    WidgetPeriod period = WidgetPeriod.fiveHour,
    bool showRemaining = false,
  }) => homeWidgetModel(
    const PhoneLinkRecord('0', 7),
    content,
    period: period,
    showRemaining: showRemaining,
  );

  test('what there is to say without values', () {
    String title(PhoneContent c) =>
        (model(c)['message']! as Map)['title'] as String;
    final p = payload([claudeSnap()]);
    expect(
      title(PhoneContent(payload: p, problem: PhoneProblem.gone)),
      contains('끊어졌어요'),
    );
    expect(
      title(PhoneContent(payload: p, problem: PhoneProblem.newer)),
      contains('업데이트'),
    );
    expect(title(const PhoneContent()), contains('아직'));
    expect(
      title(PhoneContent(payload: payload(const []))),
      contains('서비스가 없어요'),
    );
    // Values that could be read stay.
    expect(
      model(PhoneContent(payload: p, problem: PhoneProblem.unreadable)),
      contains('periods'),
    );
  });

  test('is marked with its link; without one there is nothing in it', () {
    expect(model(const PhoneContent())['generation'], 7);
    expect(
      model(PhoneContent(payload: payload([claudeSnap()])))['generation'],
      7,
    );
    expect(
      homeWidgetModel(
        null,
        PhoneContent(payload: payload([claudeSnap()])),
        period: WidgetPeriod.fiveHour,
        showRemaining: false,
      ),
      isEmpty,
    );
    // What UsageWidget.kt looks up in the app's preferences.
    expect(
      File(
        'android/app/src/main/kotlin/io/github/lumero/tokmori/UsageWidget.kt',
      ).readAsStringSync(),
      allOf(
        contains('"flutter.$phoneLinkKey"'),
        contains('"flutter.$phoneSettingsKey"'),
      ),
    );
  });

  test('rings and resets of both periods, and which one is first', () {
    final c = PhoneContent(
      payload: payload([
        claudeSnap(fiveHour: 42),
        codexSnap().copyWith(status: SnapshotStatus.stale),
        ProviderSnapshot(
          provider: ProviderId.antigravity,
          windows: const [],
          fetchedAt: fixedNow,
          status: SnapshotStatus.needsLogin,
        ),
      ]),
    );
    Map<String, Object> view(Map<String, Object> model, WidgetPeriod p) =>
        (model['periods']! as Map<String, Map<String, Object>>)[p.name]!;
    final both = model(c);
    expect(both['first'], 'fiveHour');
    expect(model(c, period: WidgetPeriod.weekly)['first'], 'weekly');
    expect(
      model(c, period: WidgetPeriod.weekly)['periods'],
      both['periods'],
      reason: 'the widget has both, whichever it shows',
    );
    // The widget reads that from the settings: a model may be older.
    expect(both, isNot(contains('hideOnLockScreen')));
    expect(both['uploadedAt'], fixedNow.millisecondsSinceEpoch);
    final five = view(both, WidgetPeriod.fiveHour);
    expect(five['period'], '5시간');
    final rings = five['rings']! as List<Map<String, Object>>;
    expect(rings.map((r) => r['name']), ['Claude Code', 'Codex', 'Gemini']);
    expect(rings.map((r) => r['short']), ['Claude', 'Codex', 'Gemini']);
    expect(rings[0]['text'], '42%');
    expect(rings[0]['share'], 42.0);
    expect(rings[0]['level'], 'low');
    expect(rings[1]['level'], 'stale');
    expect(rings[2].containsKey('text'), isFalse);
    expect(rings[2].containsKey('level'), isFalse);
    final remaining = view(
      model(c, showRemaining: true),
      WidgetPeriod.fiveHour,
    );
    final left = remaining['rings']! as List;
    expect((left[0] as Map)['text'], '58%');
    expect((left[0] as Map)['share'], 58.0);
    expect((left[0] as Map)['used'], 42.0);
    final week = view(both, WidgetPeriod.weekly);
    expect(week['period'], '주간');
    expect(week['resets'], isNot(five['resets']));
    // Mori's mood: the period's limits that are current, used (not left).
    List<Object?> used(Map<String, Object> m) => [
      for (final w in m['mood']! as List) (w as Map)['used'],
    ];
    expect(used(five), [42.0]);
    expect(used(remaining), used(five));
    expect(used(week), [55.0, 5.0]);
    expect((week['mood']! as List)[1], isNot(contains('resetAt')));
  });

  test('widget_models.tsv is what is written here', () {
    final snaps = payload([
      claudeSnap(fiveHour: 42),
      codexSnap(),
      agySnap(),
      ocSnap(),
    ]);
    final link = jsonEncode({'id': '0', 'generation': 7});
    final lines = [
      for (final (what, link, json) in [
        (
          'values',
          link,
          model(PhoneContent(payload: snaps), period: WidgetPeriod.weekly),
        ),
        ('nothing yet', link, model(const PhoneContent())),
        ('gone', link, model(const PhoneContent(problem: PhoneProblem.gone))),
        (
          'another link',
          jsonEncode({'id': '0', 'generation': 8}),
          model(PhoneContent(payload: snaps)),
        ),
      ])
        '$what\t$link\t${jsonEncode(json)}',
    ];
    _expectVectors('widget_models.tsv', lines);
  });

  test('every widget there is gets drawn again', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final receivers = RegExp(
      r'<receiver\s+android:name="\.(\w+)"[^/>]*android:label',
    ).allMatches(manifest).map((m) => m[1]);
    expect(homeWidgets, unorderedEquals(receivers));
    expect(homeWidgets, hasLength(4));
  });

  /// Without any of this One UI does not list them; it says nothing then.
  test('the lock-screen widgets are declared as One UI reads them', () {
    const res = 'android/app/src/main/res';
    String read(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    for (final (widget, name, size, layouts, width) in [
      ('LockUsageWidget', 'lock_widget', 'small', 'Small', 124),
      ('LockRingWidget', 'lock_ring_widget', 'tiny', 'Tiny', 56),
    ]) {
      final receiver = RegExp(
        '<receiver android:name="\\.$widget" (.*?)</receiver>',
      ).firstMatch(manifest)![1]!;
      // Open to the lock screen's host, as in the apps One UI is known to list.
      expect(receiver, contains('android:exported="true"'));
      expect(receiver, contains('android:label="토큰모리 잠금화면'));
      for (final (meta, file) in [
        ('android.appwidget.provider', '${name}_info'),
        ('samsung.appwidget.monotone.info', '${name}_samsung_info'),
      ]) {
        expect(
          receiver,
          contains('android:name="$meta" android:resource="@xml/$file"'),
        );
        final info = read('$res/xml/$file.xml');
        expect(info, contains('app:targetHost="lock_and_aod"'));
        expect(info, contains('app:widgetSize="$size"'));
        expect(info, contains('app:initialLayout$layouts="@layout/'));
        expect(info, contains('app:previewLayout$layouts="@layout/'));
      }
      final info = read('$res/xml/${name}_info.xml');
      // Neither a home screen's (1) nor Android's own lock screen (2).
      expect(info, contains('android:widgetCategory="0x2000"'));
      // With "colorful" One UI took another app's off its list.
      expect(info, contains('app:widgetStyle="monotone"'));
      expect(info, contains('android:minWidth="${width}dp"'));
      expect(info, contains('android:minHeight="56dp"'));
      expect(
        read('$res/xml/${name}_samsung_info.xml'),
        contains('<samsung-appwidget-info '),
      );
    }
    // Their taps go where no other app reaches; they themselves take none.
    expect(
      manifest,
      contains(
        '<receiver android:name=".LockTapReceiver" android:exported="false"/>',
      ),
    );
    final kt = read(
      'android/app/src/main/kotlin/io/github/lumero/tokmori/LockUsageWidget.kt',
    );
    expect(kt, contains('if (intent.action == ACTION_OTHER_PERIOD) return'));
    // By this word, on the image itself, One UI leaves a picture's colours.
    for (final (layout, tagged) in [
      ('lock_widget', 1),
      ('lock_widget_preview', 1),
      ('lock_ring_widget_preview', 1),
      ('usage_widget', 0),
      ('usage_widget_small', 0),
    ]) {
      final images = RegExp('<ImageView [^>]*android:tag="keepColor"')
          .allMatches(read('$res/layout/$layout.xml'));
      expect(images, hasLength(tagged), reason: layout);
    }
    // Every other widget stays as it was.
    expect('samsung.appwidget'.allMatches(manifest), hasLength(2));
    final attrs = read('$res/values/samsung_widget_attrs.xml');
    for (final flag in [
      'lock_and_aod" value="0x2',
      'monotone" value="0x2',
      'tiny" value="0x1',
      'small" value="0x2',
    ]) {
      expect(attrs, contains('<flag name="$flag"'));
    }
  });

  test('the periods UsageWidget.kt knows', () {
    final kt = File(
      'android/app/src/main/kotlin/io/github/lumero/tokmori/WidgetContent.kt',
    ).readAsStringSync();
    for (final p in WidgetPeriod.values) {
      expect(kt, contains('("${p.name}")'));
    }
  });

  test('the sprites UsageWidget.kt draws', () {
    final kt = File(
      'android/app/src/main/kotlin/io/github/lumero/tokmori/WidgetRules.kt',
    ).readAsStringSync();
    for (final s in MoriStage.values) {
      final file = MoriSprites.idle(s).split('/').last;
      expect(kt, contains('"$file"'));
      expect(File('assets/mori/$file').existsSync(), isTrue);
    }
  });

  test('widget_rules.tsv is what the rules here say', () {
    final now = fixedNow.toUtc();
    int ms(DateTime t) => t.millisecondsSinceEpoch;
    const second = Duration(seconds: 1);
    const minute = Duration(minutes: 1);
    const hour = Duration(hours: 1);
    const day = Duration(days: 1);
    final lines = <String>[];
    for (final ago in [
      -day,
      -minute * 5 - second,
      -minute * 5,
      -second,
      Duration.zero,
      minute - second,
      minute,
      minute * 30,
      minute * 30 + second,
      hour - second,
      hour,
      day - second,
      day,
      day * 40,
    ]) {
      final at = now.subtract(ago);
      lines.add(
        [
          'updated',
          ms(at),
          ms(now),
          phoneUpdatedText(at, now),
          phoneIsOld(at, now) ? 'old' : 'new',
        ].join('\t'),
      );
    }
    String countdown(DateTime at) {
      final text = formatCountdown(at, now);
      return text == resetPassedText ? phoneResetPassed : text;
    }

    for (final left in [
      -day,
      Duration.zero,
      const Duration(milliseconds: 1),
      minute - second,
      minute,
      minute * 35 + second * 59,
      hour,
      hour * 2 + minute * 10,
      day - second,
      day,
      day + minute * 59,
      day * 3 + hour * 4,
    ]) {
      final at = now.add(left);
      lines.add(['countdown', ms(at), ms(now), countdown(at)].join('\t'));
    }
    const ids = [ProviderId.claude, ProviderId.codex, ProviderId.opencodeGo];
    for (final resets in <List<(int, double)>>[
      [],
      [(35, 10)],
      [(120, 80), (35, 49.9)],
      [(120, 50), (35, 49.9)],
      [(120, 80), (35, 90), (10, 0)],
      [(-10, 99), (35, 1)],
      [(-10, 99), (-20, 1)],
      [(0, 50)],
      [(35, 60), (35, 70)],
      [(-5, 100), (200, 10), (100, 10)],
    ]) {
      final snaps = [
        for (final (i, (minutes, used)) in resets.indexed)
          ProviderSnapshot(
            provider: ids[i],
            fetchedAt: now,
            status: SnapshotStatus.ok,
            windows: [
              UsageWindow(
                id: '5h',
                label: '5시간',
                usedPercent: used,
                resetAt: now.add(minute * minutes),
              ),
            ],
          ),
      ];
      final pick = widgetReset(snaps, now);
      final text = pick == null
          ? ''
          : '${providerName(pick.owner.provider)} '
                '${widgetCountdown(snaps, now).replaceAll(resetPassedText, phoneResetPassed)}';
      lines.add(
        [
          'next',
          ms(now),
          [
            for (final s in snaps)
              '${providerName(s.provider)},'
                  '${ms(s.windows.single.resetAt!)},'
                  '${s.windows.single.usedPercent}',
          ].join(' '),
          text,
        ].join('\t'),
      );
    }
    // Mori's mood: (used, minutes to the reset), uploaded so long ago.
    for (final (ago, limits) in <(Duration, List<(double, int?)>)>[
      (Duration.zero, []),
      (Duration.zero, [(0, 60)]),
      (Duration.zero, [(49.9, 60)]),
      (Duration.zero, [(50, 60)]),
      (Duration.zero, [(79.9, null)]),
      (Duration.zero, [(80, 60)]),
      (Duration.zero, [(99.9, 60)]),
      (Duration.zero, [(100, 60)]),
      (Duration.zero, [(12, 60), (87, 35), (61, null)]),
      (minute * 20, [(100, 0), (61, 1)]),
      (minute * 20, [(100, -5)]),
      (minute * 30, [(87, 60)]),
      (minute * 30 + second, [(87, 60)]),
      (-minute * 6, [(100, 60)]),
    ]) {
      final at = now.subtract(ago);
      final windows = [
        for (final (i, (used, minutes)) in limits.indexed)
          UsageWindow(
            id: '$i',
            label: '',
            usedPercent: used,
            resetAt: minutes == null ? null : now.add(minute * minutes),
          ),
      ];
      final stage = phoneMoriStage(
        [
          ProviderSnapshot(
            provider: ProviderId.claude,
            fetchedAt: at,
            status: SnapshotStatus.ok,
            windows: windows,
          ),
        ],
        now,
        uploadedAt: at,
      );
      lines.add(
        [
          'mood',
          ms(at),
          ms(now),
          [
            for (final w in windows)
              '${w.usedPercent},${w.resetAt == null ? '' : ms(w.resetAt!)}',
          ].join(' '),
          stage.name,
        ].join('\t'),
      );
    }
    _expectVectors('widget_rules.tsv', lines);
  });
}

void _expectVectors(String name, List<String> lines) {
  final file = File('android/app/src/test/resources/$name');
  if (Platform.environment['TOKMORI_WRITE_VECTORS'] == '1') {
    file.writeAsStringSync('${lines.join('\n')}\n');
  }
  expect(
    file.readAsStringSync().replaceAll('\r\n', '\n').trim().split('\n'),
    lines,
    reason:
        'A rule changed: run this test with TOKMORI_WRITE_VECTORS=1, then '
        'gradlew :app:testDebugUnitTest, and change the Kotlin to match',
  );
}
