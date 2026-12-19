import 'dart:async';

import '../shared/app_menu.dart';
import 'native_shell.dart' show popupNotShown;

/// Opens the widget's and the tray's menus (the runner's popup) and runs
/// the choice.
///
/// - A choice does what the menu showed ([menuChoice]): built from the
///   state when it opened, checked against the state when it is chosen.
/// - Opening a menu while one is open replaces it (the runner closes the
///   old one): a second right-click opens the menu again where it was
///   clicked, and the old menu's late answer is ignored.
/// - When the runner could not show the tray's popup, the same items open
///   as the plain Windows menu ([systemMenu]); its choice comes back
///   through [choseFromSystemMenu]. The widget has no such fallback.
class MenuPresenter {
  MenuPresenter({
    required this.show,
    required this.context,
    required this.run,
    required this.systemMenu,
  });

  /// Shows the popup: the chosen id, null (dismissed) or [popupNotShown].
  final Future<int?> Function(List<MenuEntry> entries, {required bool tray})
  show;

  /// The app's state now.
  final MenuContext Function() context;
  final Future<void> Function(MenuChoice choice) run;
  final void Function(List<MenuEntry> entries) systemMenu;

  int _latest = 0;

  /// The state the open system menu showed; null when none is open.
  MenuContext? _systemShown;

  Future<void> open({required bool tray}) async {
    final shown = context();
    final entries = tray ? trayMenu(shown) : widgetMenu(shown);
    final turn = ++_latest;
    _systemShown = null;
    final id = await show(entries, tray: tray);
    if (turn != _latest) return;
    if (id == popupNotShown) {
      if (tray) {
        _systemShown = shown;
        systemMenu(entries);
      }
      return;
    }
    await _choose(MenuAction.fromId(id), shown);
  }

  /// A choice in the system menu [open] showed (once).
  Future<void> choseFromSystemMenu(MenuAction action) async {
    final shown = _systemShown;
    _systemShown = null;
    if (shown != null) await _choose(action, shown);
  }

  Future<void> _choose(MenuAction? action, MenuContext shown) async {
    if (action == null) return;
    final choice = menuChoice(action, shown, context());
    if (choice != null) await run(choice);
  }
}
