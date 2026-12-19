import 'dart:io';

import 'package:tray_manager/tray_manager.dart';

/// The tray icon: the program icon (16-48 px layers, so Windows picks a
/// sharp one at every scale), relative to the Flutter asset bundle.
const trayIconAsset = 'assets/tray/app.ico';

/// The tray icon: the program icon, a usage tooltip and the menu
/// 대시보드 / 위젯 / 새로고침 / 알림 1시간 끄기 / 종료. Left click toggles
/// the window.
class TrayController {
  TrayController({
    required this.onDashboard,
    required this.onWidget,
    required this.onRefresh,
    required this.onMute,
    required this.onQuit,
    required this.onToggle,
  });

  final void Function() onDashboard;
  final void Function() onWidget;
  final void Function() onRefresh;
  final void Function() onMute;
  final void Function() onQuit;
  final void Function() onToggle;

  TrayIcon? _icon;
  Menu? _menu;
  final List<MenuItem> _items = [];
  String? _tooltip;
  MenuItem? _mute;

  /// Returns false when the platform refused to create the icon.
  bool init() {
    final icon = TrayIcon.create();
    final menu = Menu.create();
    if (icon == null || menu == null) {
      stderr.writeln('tray: icon could not be created');
      return false;
    }
    MenuItem? add(
      String label,
      void Function() action, {
      MenuItemType type = MenuItemType.normal,
    }) {
      final item = MenuItem.createWithLabelAndType(label, type);
      if (item == null) return null;
      item.addListener((e) {
        if (e is MenuItemClickedEvent) action();
      });
      _items.add(item);
      menu.addItem(item);
      return item;
    }

    add('대시보드', onDashboard);
    add('위젯', onWidget);
    add('새로고침', onRefresh);
    menu.addSeparator();
    _mute = add('알림 1시간 끄기', onMute, type: MenuItemType.checkbox);
    menu.addSeparator();
    add('종료', onQuit);

    icon.setContextMenu(menu);
    icon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
    icon.addListener((e) {
      if (e is TrayIconClickedEvent) onToggle();
    });
    final image = ImageAsset.fromAsset(trayIconAsset);
    if (image != null) {
      icon.icon = image;
    } else {
      stderr.writeln('tray: icon asset not found');
    }
    _icon = icon;
    _menu = menu;
    setTooltip('토큰모리');
    icon.setVisible(true);
    return true;
  }

  void setTooltip(String tooltip) {
    final icon = _icon;
    if (icon == null) return;
    if (tooltip != _tooltip) {
      icon.setTooltip(tooltip);
      _tooltip = tooltip;
    }
  }

  /// "알림 1시간 끄기", or while paused "알림 끔 · N분 남음" with a check.
  void setMute(String label, {required bool on}) {
    final item = _mute;
    if (item == null) return;
    if (item.label != label) item.label = label;
    item.state = on ? MenuItemState.checked : MenuItemState.unchecked;
  }

  void dispose() {
    _icon?.setVisible(false);
    _icon?.dispose();
    _menu?.dispose();
    for (final i in _items) {
      i.dispose();
    }
    _items.clear();
    _icon = null;
    _menu = null;
    _mute = null;
  }
}
