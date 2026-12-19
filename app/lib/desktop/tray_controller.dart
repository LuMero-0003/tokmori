import 'dart:io';

import 'package:tray_manager/tray_manager.dart';

import '../shared/app_menu.dart';

/// The tray icon: the program icon (16-48 px layers, so Windows picks a
/// sharp one at every scale), relative to the Flutter asset bundle.
const trayIconAsset = 'assets/tray/app.ico';

/// The tray icon: the program icon and a usage tooltip. Left click toggles
/// the window ([onToggle]); right click asks for the menu ([onMenu]), which
/// the app draws as its own popup (the same as the widget's). When that
/// popup cannot open, [openSystemMenu] shows the same items as a plain
/// Windows menu instead.
class TrayController {
  TrayController({
    required this.onToggle,
    required this.onMenu,
    required this.onAction,
  });

  final void Function() onToggle;
  final void Function() onMenu;

  /// A choice in the fallback system menu.
  final void Function(MenuAction action) onAction;

  TrayIcon? _icon;
  Menu? _menu;
  final List<MenuItem> _items = [];
  late final _tooltip = TrayTooltip((text) => _icon?.setTooltip(text));

  /// Returns false when the platform refused to create the icon.
  bool init() {
    final icon = TrayIcon.create();
    if (icon == null) {
      stderr.writeln('tray: icon could not be created');
      return false;
    }
    // The app opens its own menu on a right click.
    icon.setContextMenuTrigger(ContextMenuTrigger.none);
    icon.addListener((e) {
      if (e is TrayIconClickedEvent) onToggle();
      if (e is TrayIconRightClickedEvent) onMenu();
    });
    final image = ImageAsset.fromAsset(trayIconAsset);
    if (image != null) {
      icon.icon = image;
    } else {
      stderr.writeln('tray: icon asset not found');
    }
    _icon = icon;
    setTooltip('토큰모리');
    icon.setVisible(true);
    return true;
  }

  /// The tray plugin's id of the icon (the runner finds its rectangle by
  /// it); null without an icon.
  int? get iconId => _icon?.getId();

  void setTooltip(String tooltip) {
    if (_icon != null) _tooltip.set(tooltip);
  }

  /// See [TrayTooltip.hiddenWhile].
  Future<T> withoutTooltip<T>(Future<T> Function() menu) =>
      _icon == null ? menu() : _tooltip.hiddenWhile(menu);

  /// Shows [entries] as a plain Windows menu at the pointer (headers as
  /// disabled lines). For when the app's own popup could not open.
  void openSystemMenu(List<MenuEntry> entries) {
    final icon = _icon;
    if (icon == null) return;
    final menu = Menu.create();
    if (menu == null) {
      stderr.writeln('tray: menu could not be created');
      return;
    }
    final items = <MenuItem>[];
    for (final e in entries) {
      if (e.isSeparator) {
        menu.addSeparator();
        continue;
      }
      final action = e.action;
      final item = MenuItem.createWithLabelAndType(
        e.label,
        e.checked ? MenuItemType.checkbox : MenuItemType.normal,
      );
      if (item == null) continue;
      if (e.checked) item.state = MenuItemState.checked;
      item.isEnabled = e.enabled && action != null;
      if (action != null) {
        item.addListener((ev) {
          if (ev is MenuItemClickedEvent) onAction(action);
        });
      }
      items.add(item);
      menu.addItem(item);
    }
    // The new menu is in place before the previous one is released.
    icon.setContextMenu(menu);
    _clearMenu();
    _menu = menu;
    _items.addAll(items);
    if (!icon.openContextMenu()) stderr.writeln('tray: menu did not open');
  }

  void _clearMenu() {
    _menu?.dispose();
    for (final i in _items) {
      i.dispose();
    }
    _items.clear();
    _menu = null;
  }

  void dispose() {
    _icon?.setVisible(false);
    _icon?.dispose();
    _clearMenu();
    _icon = null;
  }
}

/// The tray icon's tooltip text, given to [_apply] when it changes.
class TrayTooltip {
  TrayTooltip(this._apply);

  final void Function(String text) _apply;
  String? _text;
  bool _hidden = false;

  void set(String text) {
    if (text == _text) return;
    _text = text;
    if (!_hidden) _apply(text);
  }

  /// No tooltip until [menu] completes, then the latest text: Windows
  /// keeps the icon's tooltip up while the pointer is on the app's own
  /// menu (it never sees the pointer leave the icon), over its lower items.
  Future<T> hiddenWhile<T>(Future<T> Function() menu) async {
    if (_hidden) return menu();
    _hidden = true;
    _apply('');
    try {
      return await menu();
    } finally {
      _hidden = false;
      _apply(_text ?? '');
    }
  }
}
