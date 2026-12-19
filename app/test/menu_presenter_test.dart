// The app's popup menus: which choice runs, the fallback and a second
// right-click (review 2 M-1, M-2, M-4, M-6, I-6).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/desktop/menu_presenter.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/app_menu.dart';

import 'support/fixtures.dart';

void main() {
  late MenuContext now;
  late List<Completer<int?>> shows;
  late List<bool> showTray;
  late List<List<MenuEntry>> systemMenus;
  late List<MenuChoice> ran;
  late MenuPresenter menus;

  MenuContext ctx({WindowMode mode = WindowMode.widget, Duration? muteLeft}) =>
      MenuContext(
        mode: mode,
        windowShown: true,
        settings: const Settings(),
        appVersion: '0.3.1',
        snapshots: allSnaps(),
        now: fixedNow,
        muteLeft: muteLeft,
      );

  setUp(() {
    now = ctx();
    shows = [];
    showTray = [];
    systemMenus = [];
    ran = [];
    menus = MenuPresenter(
      show: (entries, {required tray}) {
        showTray.add(tray);
        final c = Completer<int?>();
        shows.add(c);
        return c.future;
      },
      context: () => now,
      run: (c) async => ran.add(c),
      systemMenu: systemMenus.add,
    );
  });

  test('a choice runs once, as the menu showed it', () async {
    now = ctx(muteLeft: const Duration(minutes: 1));
    final f = menus.open(tray: true);
    // The pause ran out while the menu was open.
    now = ctx();
    shows.single.complete(MenuAction.mute.id);
    await f;
    expect(ran, [(action: MenuAction.mute, turnOn: false)]);
    expect(showTray, [true]);
  });

  test('a widget command after the mode changed does nothing', () async {
    final f = menus.open(tray: false);
    now = ctx(mode: WindowMode.dashboard);
    shows.single.complete(MenuAction.pinTop.id);
    await f;
    expect(ran, isEmpty);
  });

  test('dismissed: nothing runs, no system menu', () async {
    final f = menus.open(tray: true);
    shows.single.complete(null);
    await f;
    expect(ran, isEmpty);
    expect(systemMenus, isEmpty);
  });

  test('tray popup refused: the system menu once, with the same items, '
      'and its choice uses the state it showed', () async {
    now = ctx(muteLeft: const Duration(minutes: 5));
    final f = menus.open(tray: true);
    shows.single.complete(popupNotShown);
    await f;
    expect(systemMenus, hasLength(1));
    expect(
      [for (final e in systemMenus.single) e.label],
      [
        for (final e in trayMenu(ctx(muteLeft: const Duration(minutes: 5))))
          e.label,
      ],
    );
    now = ctx();
    await menus.choseFromSystemMenu(MenuAction.mute);
    await menus.choseFromSystemMenu(MenuAction.mute);
    expect(ran, [(action: MenuAction.mute, turnOn: false)], reason: 'once');
  });

  test('widget popup refused: no system menu', () async {
    final f = menus.open(tray: false);
    shows.single.complete(popupNotShown);
    await f;
    expect(systemMenus, isEmpty);
    expect(ran, isEmpty);
  });

  test(
    'a second right-click opens a new menu; the first one is over',
    () async {
      final first = menus.open(tray: true);
      final second = menus.open(tray: true);
      expect(shows, hasLength(2), reason: 'not ignored while one is open');
      // The runner closed the first one (null), or its answer comes late.
      shows[0].complete(MenuAction.quit.id);
      shows[1].complete(MenuAction.refresh.id);
      await Future.wait([first, second]);
      expect(ran, [(action: MenuAction.refresh, turnOn: null)]);
    },
  );

  test('a late refusal of a replaced menu opens no system menu', () async {
    final first = menus.open(tray: true);
    final second = menus.open(tray: true);
    shows[0].complete(popupNotShown);
    shows[1].complete(null);
    await Future.wait([first, second]);
    expect(systemMenus, isEmpty);
  });
}
