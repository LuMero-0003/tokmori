import 'dart:io';

import 'package:tokmori_core/tokmori_core.dart';
import 'package:tray_manager/tray_manager.dart';

/// Tray icon file per Mori stage, relative to the Flutter asset bundle.
String trayIconAsset(MoriStage s) => 'assets/tray/${s.name}.ico';

/// The tray icon: Mori's face by stage, a usage tooltip and the menu
/// 대시보드 / 위젯 / 새로고침 / 종료. Left click toggles the window.
class TrayController {
  TrayController({
    required this.onDashboard,
    required this.onWidget,
    required this.onRefresh,
    required this.onQuit,
    required this.onToggle,
  });

  final void Function() onDashboard;
  final void Function() onWidget;
  final void Function() onRefresh;
  final void Function() onQuit;
  final void Function() onToggle;

  TrayIcon? _icon;
  Menu? _menu;
  final List<MenuItem> _items = [];
  MoriStage? _stage;
  String? _tooltip;

  /// Returns false when the platform refused to create the icon.
  bool init() {
    final icon = TrayIcon.create();
    final menu = Menu.create();
    if (icon == null || menu == null) {
      stderr.writeln('tray: icon could not be created');
      return false;
    }
    void add(String label, void Function() action) {
      final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal);
      if (item == null) return;
      item.addListener((e) {
        if (e is MenuItemClickedEvent) action();
      });
      _items.add(item);
      menu.addItem(item);
    }

    add('대시보드', onDashboard);
    add('위젯', onWidget);
    add('새로고침', onRefresh);
    menu.addSeparator();
    add('종료', onQuit);

    icon.setContextMenu(menu);
    icon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
    icon.addListener((e) {
      if (e is TrayIconClickedEvent) onToggle();
    });
    _icon = icon;
    _menu = menu;
    update(MoriStage.calm, '토큰모리');
    icon.setVisible(true);
    return true;
  }

  void update(MoriStage stage, String tooltip) {
    final icon = _icon;
    if (icon == null) return;
    if (stage != _stage) {
      final image =
          ImageAsset.fromAsset(trayIconAsset(stage)) ??
          ImageAsset.fromAsset('assets/tray/${stage.name}.png');
      if (image != null) {
        icon.icon = image;
        _stage = stage;
      } else {
        stderr.writeln('tray: icon asset for ${stage.name} not found');
      }
    }
    if (tooltip != _tooltip) {
      icon.setTooltip(tooltip);
      _tooltip = tooltip;
    }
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
  }
}
