import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/app_menu.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  MenuContext ctx({
    WindowMode mode = WindowMode.widget,
    bool windowShown = true,
    Settings settings = const Settings(),
    String? offered,
    Duration? muteLeft,
    Map<ProviderId, ProviderSnapshot>? snaps,
  }) => MenuContext(
    mode: mode,
    windowShown: windowShown,
    settings: settings,
    offeredVersion: offered,
    muteLeft: muteLeft,
    appVersion: '0.3.1',
    snapshots: snaps ?? allSnaps(),
    now: fixedNow,
  );

  List<MenuAction?> actions(List<MenuEntry> e) => [
    for (final x in e)
      if (!x.isHeader) x.action,
  ];

  group('widget menu', () {
    test('the same items, labels, icons and order as before', () {
      final e = widgetMenu(ctx());
      expect(actions(e), [
        MenuAction.refresh,
        null,
        MenuAction.showRemaining,
        MenuAction.mute,
        null,
        MenuAction.showWeekly,
        MenuAction.pinDesktop,
        MenuAction.pinTop,
        MenuAction.lockPosition,
        MenuAction.resetSize,
        null,
        MenuAction.openDashboard,
        MenuAction.quit,
      ]);
      String label(MenuAction a) => e.firstWhere((x) => x.action == a).label;
      int icon(MenuAction a) => e.firstWhere((x) => x.action == a).icon;
      expect(label(MenuAction.refresh), '새로고침');
      expect(icon(MenuAction.refresh), 0xE72C);
      expect(label(MenuAction.openDashboard), '대시보드 열기');
      expect(icon(MenuAction.pinDesktop), 0xE7F4);
      expect(icon(MenuAction.pinTop), 0xE718);
      expect(e.where((x) => x.isHeader), isEmpty);
    });

    test('update item first while one is offered', () {
      final e = widgetMenu(ctx(offered: '0.3.2'));
      expect(e.first.action, MenuAction.installUpdate);
      expect(e.first.label, '업데이트 설치 (0.3.2)');
      expect(e[1].isSeparator, isTrue);
      expect(widgetMenu(ctx()).first.action, MenuAction.refresh);
    });
  });

  group('pin states', () {
    for (final pin in WidgetPin.values) {
      test('exactly one pin is checked: $pin', () {
        final e = widgetMenu(ctx(settings: Settings(widgetPin: pin)));
        bool checked(MenuAction a) =>
            e.firstWhere((x) => x.action == a).checked;
        expect(checked(MenuAction.pinDesktop), pin == WidgetPin.desktop);
        expect(checked(MenuAction.pinTop), pin == WidgetPin.alwaysOnTop);
      });
    }

    test('크기 초기화 is disabled while the position is locked', () {
      MenuEntry reset(bool locked) =>
          widgetMenu(ctx(settings: Settings(widgetLocked: locked)))
              .firstWhere((x) => x.action == MenuAction.resetSize);
      expect(reset(true).enabled, isFalse);
      expect(reset(false).enabled, isTrue);
      final lock = widgetMenu(ctx(settings: const Settings(widgetLocked: true)))
          .firstWhere((x) => x.action == MenuAction.lockPosition);
      expect(lock.checked, isTrue);
    });
  });

  group('mute', () {
    test('label and check follow the pause', () {
      MenuEntry mute(Duration? left) =>
          trayMenu(ctx(muteLeft: left))
              .firstWhere((x) => x.action == MenuAction.mute);
      expect(mute(null).label, '알림 1시간 끄기');
      expect(mute(null).checked, isFalse);
      expect(
        mute(const Duration(minutes: 41, seconds: 5)).label,
        '알림 끔 · 42분 남음',
      );
      expect(mute(const Duration(minutes: 41)).checked, isTrue);
    });
  });

  group('5시간 / 주간', () {
    test('a checked item, first among the widget items, in both menus', () {
      for (final period in WidgetPeriod.values) {
        final c = ctx(settings: Settings(widgetPeriod: period));
        for (final e in [widgetMenu(c), trayMenu(c)]) {
          final item = e.firstWhere((x) => x.action == MenuAction.showWeekly);
          expect(item.label, '주간 사용량 보기');
          expect(item.checked, period == WidgetPeriod.weekly);
          expect(item.enabled, isTrue);
        }
      }
      expect(MenuAction.fromId(14), MenuAction.showWeekly);
    });

    test('it does what the menu showed, and only in widget mode', () {
      final weekly = ctx(
        settings: const Settings(widgetPeriod: WidgetPeriod.weekly),
      );
      expect(menuChoice(MenuAction.showWeekly, ctx(), ctx()), (
        action: MenuAction.showWeekly,
        turnOn: true,
      ));
      expect(menuChoice(MenuAction.showWeekly, weekly, ctx()), (
        action: MenuAction.showWeekly,
        turnOn: false,
      ));
      // Locked: still works (it moves nothing).
      final locked = ctx(settings: const Settings(widgetLocked: true));
      expect(menuChoice(MenuAction.showWeekly, locked, locked), isNotNull);
      expect(
        menuChoice(
          MenuAction.showWeekly,
          ctx(),
          ctx(mode: WindowMode.dashboard),
        ),
        isNull,
      );
    });
  });

  group('tray menu', () {
    test('widget mode: header, switch, actions, the widget group, quit', () {
      final e = trayMenu(ctx(offered: '0.3.2'));
      expect(e.first.isHeader, isTrue);
      expect(e.first.label, '토큰모리 0.3.1');
      expect(actions(e), [
        null,
        MenuAction.installUpdate,
        null,
        MenuAction.openDashboard,
        MenuAction.refresh,
        MenuAction.openStats,
        MenuAction.openSettings,
        null,
        MenuAction.showWeekly,
        MenuAction.pinDesktop,
        MenuAction.pinTop,
        MenuAction.lockPosition,
        MenuAction.resetSize,
        null,
        MenuAction.showRemaining,
        MenuAction.mute,
        null,
        MenuAction.quit,
      ]);
    });

    test('dashboard mode: the widget group is hidden, not disabled', () {
      final e = trayMenu(ctx(mode: WindowMode.dashboard));
      final a = actions(e);
      expect(a, contains(MenuAction.switchToWidget));
      expect(a, isNot(contains(MenuAction.openDashboard)));
      for (final w in [
        MenuAction.showWeekly,
        MenuAction.pinDesktop,
        MenuAction.pinTop,
        MenuAction.lockPosition,
        MenuAction.resetSize,
      ]) {
        expect(a, isNot(contains(w)));
      }
    });

    test('a hidden dashboard can be opened as well as switched', () {
      final a = actions(
        trayMenu(ctx(mode: WindowMode.dashboard, windowShown: false)),
      );
      expect(
        a.indexOf(MenuAction.openDashboard),
        1,
        reason: "after the header",
      );
      expect(a, contains(MenuAction.switchToWidget));
    });

    test('statistics only when they are on', () {
      final off = trayMenu(ctx(settings: const Settings(statsEnabled: false)));
      expect(actions(off), isNot(contains(MenuAction.openStats)));
    });

    test('a summary line per shown service, the shortest window first', () {
      final e = trayMenu(ctx());
      final lines = [
        for (final x in e.skip(1))
          if (x.isHeader) x.label,
      ];
      expect(lines, hasLength(const Settings().visibleProviders.length));
      expect(lines.first, startsWith('Claude 42% · '));
      for (final l in lines) {
        expect(l.length, lessThanOrEqualTo(40), reason: l);
      }
    });

    test('labels and icons are shared with the widget menu', () {
      final tray = trayMenu(ctx());
      final widget = widgetMenu(ctx());
      for (final w in widget.where((x) => x.action != null)) {
        final t = tray.where((x) => x.action == w.action);
        if (t.isEmpty) continue;
        expect(t.single.label, w.label);
        expect(t.single.icon, w.icon);
        expect(t.single.checked, w.checked);
        expect(t.single.enabled, w.enabled);
      }
    });

    test('ids are unique and stable', () {
      final ids = MenuAction.values.map((a) => a.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
      expect(MenuAction.fromId(MenuAction.quit.id), MenuAction.quit);
      expect(MenuAction.fromId(999), isNull);
    });
  });

  group('tray tooltip', () {
    ProviderSnapshot snap(ProviderId id, double pct) => ProviderSnapshot(
      provider: id,
      windows: [win('5h', '5시간', pct, duration: const Duration(hours: 5))],
      fetchedAt: fixedNow,
      status: SnapshotStatus.ok,
    );

    test('one line per service, the most used first', () {
      final tip = trayTooltip(
        {
          ProviderId.claude: snap(ProviderId.claude, 10),
          ProviderId.codex: snap(ProviderId.codex, 90),
          ProviderId.antigravity: snap(ProviderId.antigravity, 50),
        },
        [ProviderId.claude, ProviderId.codex, ProviderId.antigravity],
      );
      expect(tip.split('\n'), [
        '토큰모리',
        'Codex 5시간 90%',
        'Gemini 5시간 50%',
        'Claude 5시간 10%',
      ]);
    });

    test('never past 127 characters and never a cut line', () {
      final long = ProviderSnapshot(
        provider: ProviderId.opencodeGo,
        windows: [
          for (final (id, d) in [
            ('5h', const Duration(hours: 5)),
            ('7d', const Duration(days: 7)),
            ('30d', const Duration(days: 30)),
          ])
            win(id, '아주 긴 이름의 창 $id', 50, duration: d),
        ],
        fetchedAt: fixedNow,
        status: SnapshotStatus.stale,
      );
      final snaps = {...allSnaps(), ProviderId.opencodeGo: long};
      final tip = trayTooltip(snaps, [...ProviderId.values]);
      expect(tip.length, lessThanOrEqualTo(127));
      final lines = tip.split('\n');
      expect(lines.first, '토큰모리');
      final allowed = allowedTooltipLines(snaps.values);
      final rest = lines.skip(1).toList();
      final more = rest.isNotEmpty && rest.last.startsWith('외 ')
          ? rest.removeLast()
          : null;
      for (final l in rest) {
        expect(allowed, contains(l), reason: 'a whole or short line: $l');
      }
      expect(rest.toSet(), hasLength(rest.length), reason: 'each once');
      if (more != null) {
        expect(more, '외 ${snaps.length - rest.length}개');
      } else {
        expect(rest, hasLength(snaps.length));
      }
    });
  });

  group('the runner call', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('tokmori/window.test');

    test('tray anchor, headers and the refused result', () async {
      Map<Object?, Object?>? args;
      Object? answer = popupNotShown;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            args = call.arguments as Map<Object?, Object?>;
            return answer;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final shell = NativeShell(channel: channel);
      const c = Color(0xFF000000);
      const theme = PopupTheme(
        background: c,
        text: c,
        muted: c,
        hover: c,
        accent: c,
        border: c,
        shadow: c,
      );
      final items = [for (final e in trayMenu(ctx())) PopupItem.of(e)];
      expect(await shell.showMenu(items, theme, tray: true), popupNotShown);
      expect(args!['anchor'], 'tray');
      final sent = (args!['items'] as List).cast<Map<Object?, Object?>>();
      expect(sent.first['header'], 1);
      expect(sent[1]['header'], 2);
      expect(sent.where((m) => m['header'] == 0).first['separator'], isTrue);
      expect(args!.containsKey('trayIcon'), isFalse);
      expect(
        await shell.showMenu(items, theme, tray: true, trayIcon: 7),
        popupNotShown,
      );
      expect(args!['trayIcon'], 7);
      answer = null;
      expect(await shell.showMenu(items, theme), isNull);
      expect(args!['anchor'], 'pointer');
    });

    test(
      'a failed call is "not shown", not "dismissed" (review 2 I-6)',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              throw PlatformException(code: 'bad_args');
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        const c = Color(0xFF000000);
        const theme = PopupTheme(
          background: c,
          text: c,
          muted: c,
          hover: c,
          accent: c,
          border: c,
          shadow: c,
        );
        final items = [for (final e in trayMenu(ctx())) PopupItem.of(e)];
        expect(
          await NativeShell(channel: channel).showMenu(items, theme),
          popupNotShown,
        );
        // No runner at all (no handler): the same.
        expect(
          await NativeShell(channel: const MethodChannel('tokmori/none.test'))
              .showMenu(items, theme),
          popupNotShown,
        );
      },
    );
  });

  group('review 2 M-1 / M-2: a choice does what the menu showed', () {
    const widget = WindowMode.widget;
    const dash = WindowMode.dashboard;

    test('mute: the shown state decides on or off, not a toggle', () {
      final mutedShown = ctx(muteLeft: const Duration(minutes: 1));
      // The pause ran out while the menu was open: "알림 켜기" stays off.
      expect(menuChoice(MenuAction.mute, mutedShown, ctx()), (
        action: MenuAction.mute,
        turnOn: false,
      ));
      expect(
        menuChoice(
          MenuAction.mute,
          ctx(),
          ctx(muteLeft: const Duration(minutes: 30)),
        ),
        (action: MenuAction.mute, turnOn: true),
      );
    });

    test('lock and remaining: explicit targets from the shown menu', () {
      const locked = Settings(widgetLocked: true);
      expect(
        menuChoice(MenuAction.lockPosition, ctx(settings: locked), ctx()),
        (action: MenuAction.lockPosition, turnOn: false),
      );
      expect(
        menuChoice(MenuAction.lockPosition, ctx(), ctx(settings: locked)),
        (action: MenuAction.lockPosition, turnOn: true),
      );
      const remaining = Settings(showRemaining: true);
      expect(
        menuChoice(MenuAction.showRemaining, ctx(settings: remaining), ctx()),
        (action: MenuAction.showRemaining, turnOn: false),
      );
    });

    for (final a in [
      MenuAction.pinDesktop,
      MenuAction.pinTop,
      MenuAction.lockPosition,
      MenuAction.resetSize,
    ]) {
      test('$a: only while the widget is still the mode', () {
        expect(menuChoice(a, ctx(mode: widget), ctx(mode: dash)), isNull);
        expect(menuChoice(a, ctx(mode: dash), ctx(mode: widget)), isNull);
        expect(menuChoice(a, ctx(mode: widget), ctx(mode: widget)), isNotNull);
      });
    }

    test('reset size: not once the position got locked', () {
      expect(
        menuChoice(
          MenuAction.resetSize,
          ctx(),
          ctx(settings: const Settings(widgetLocked: true)),
        ),
        isNull,
      );
    });

    test('stats: not once statistics were turned off', () {
      const on = Settings(statsEnabled: true);
      const off = Settings(statsEnabled: false);
      expect(
        menuChoice(MenuAction.openStats, ctx(settings: on), ctx(settings: off)),
        isNull,
      );
      expect(
        menuChoice(MenuAction.openStats, ctx(settings: on), ctx(settings: on)),
        (action: MenuAction.openStats, turnOn: null),
      );
    });

    test('everything else passes unchanged', () {
      for (final a in [
        MenuAction.refresh,
        MenuAction.openDashboard,
        MenuAction.switchToWidget,
        MenuAction.openSettings,
        MenuAction.quit,
        MenuAction.installUpdate,
      ]) {
        expect(menuChoice(a, ctx(mode: dash), ctx(mode: widget)), (
          action: a,
          turnOn: null,
        ));
      }
    });
  });
}

/// Every line the tooltip may show for [snaps]: each provider's whole
/// line, or its short one (name, shortest window, percent).
Set<String> allowedTooltipLines(Iterable<ProviderSnapshot> snaps) => {
  for (final s in snaps) ...[
    providerLine(s),
    switch (s.balances.isEmpty ? selectRings(s.windows).outer : null) {
      final w? =>
        '${providerName(s.provider)} ${w.label} ${percentText(w.usedPercent)}'
            // Short lines keep the stale marker too (0.3.5 review #9).
            '${showsStale(s, DateTime.now().toUtc()) ? ' (오래된 값)' : ''}',
      null => providerName(s.provider),
    },
  ],
};
