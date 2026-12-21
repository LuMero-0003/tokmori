import 'package:tokmori_core/tokmori_core.dart';

import '../desktop/notifier.dart' show alertMuteLabel;
import '../desktop/update_controller.dart' show updateMenuLabel;
import '../settings.dart';
import 'provider_meta.dart';
import 'usage_ring.dart';

/// Everything the widget's right-click menu and the tray menu can do. The
/// [id]s go to the runner's popup menu and back; they never change.
enum MenuAction {
  refresh(1),
  pinDesktop(2),
  pinTop(3),
  lockPosition(4),
  openDashboard(5),
  quit(6),
  showRemaining(7),
  mute(8),
  resetSize(9),
  installUpdate(10),
  switchToWidget(11),
  openStats(12),
  openSettings(13),
  showWeekly(14);

  const MenuAction(this.id);
  final int id;

  static MenuAction? fromId(int? id) {
    for (final a in values) {
      if (a.id == id) return a;
    }
    return null;
  }
}

/// One line of a menu: an action, a separator, or a header (text that is
/// not chosen: the tray menu's title and usage lines).
class MenuEntry {
  const MenuEntry(
    MenuAction this.action,
    this.label, {
    this.icon = 0,
    this.checked = false,
    this.enabled = true,
  }) : isSeparator = false,
       isHeader = false,
       isTitle = false;

  const MenuEntry.separator()
    : action = null,
      label = '',
      icon = 0,
      checked = false,
      enabled = false,
      isSeparator = true,
      isHeader = false,
      isTitle = false;

  const MenuEntry.header(this.label, {this.isTitle = false})
    : action = null,
      icon = 0,
      checked = false,
      enabled = false,
      isSeparator = false,
      isHeader = true;

  final MenuAction? action;
  final String label;

  /// Segoe Fluent Icons code point; 0 for none.
  final int icon;
  final bool checked;
  final bool enabled;
  final bool isSeparator;
  final bool isHeader;

  /// The header's first line (app name and version).
  final bool isTitle;

  @override
  String toString() => isSeparator ? '—' : '$action $label';
}

/// What both menus are built from.
class MenuContext {
  const MenuContext({
    required this.mode,
    required this.windowShown,
    required this.settings,
    required this.appVersion,
    required this.snapshots,
    required this.now,
    this.offeredVersion,
    this.muteLeft,
  });

  /// The window's mode (also while it is hidden in the tray).
  final WindowMode mode;
  final bool windowShown;
  final Settings settings;
  final String appVersion;
  final Map<ProviderId, ProviderSnapshot> snapshots;
  final DateTime now;

  /// An update ready to install.
  final String? offeredVersion;

  /// Time left of "알림 1시간 끄기"; null when alerts are not paused.
  final Duration? muteLeft;

  bool get muted => muteLeft != null && muteLeft! > Duration.zero;
}

// The single definition of every item: label, icon and state.

MenuEntry _install(MenuContext c) => MenuEntry(
  MenuAction.installUpdate,
  updateMenuLabel(c.offeredVersion!),
  icon: 0xE896,
);
const _refresh = MenuEntry(MenuAction.refresh, '새로고침', icon: 0xE72C);
const _dashboard = MenuEntry(MenuAction.openDashboard, '대시보드 열기', icon: 0xE8A7);
const _toWidget = MenuEntry(MenuAction.switchToWidget, '위젯으로 전환', icon: 0xE8A1);
const _stats = MenuEntry(MenuAction.openStats, '통계 열기', icon: 0xE9D2);
const _settings = MenuEntry(MenuAction.openSettings, '설정 열기', icon: 0xE713);
const _quit = MenuEntry(MenuAction.quit, '종료', icon: 0xE7E8);

MenuEntry _remaining(MenuContext c) => MenuEntry(
  MenuAction.showRemaining,
  '남은 양으로 보기',
  icon: 0xE7B3,
  checked: c.settings.showRemaining,
);

MenuEntry _mute(MenuContext c) => MenuEntry(
  MenuAction.mute,
  alertMuteLabel(c.muted ? c.muteLeft : null),
  icon: 0xE7ED,
  checked: c.muted,
);

/// 주간 사용량 보기 (the widget's 5시간 / 주간 view), 바탕화면에 붙이기 /
/// 항상 위 (one of them is always checked), 위치 고정, 크기 초기화 (not
/// while the position is locked).
List<MenuEntry> _widgetGroup(MenuContext c) => [
  MenuEntry(
    MenuAction.showWeekly,
    '주간 사용량 보기',
    icon: 0xE787,
    checked: c.settings.widgetPeriod == WidgetPeriod.weekly,
  ),
  MenuEntry(
    MenuAction.pinDesktop,
    '바탕화면에 붙이기',
    icon: 0xE7F4,
    checked: c.settings.widgetPin == WidgetPin.desktop,
  ),
  MenuEntry(
    MenuAction.pinTop,
    '항상 위',
    icon: 0xE718,
    checked: c.settings.widgetPin == WidgetPin.alwaysOnTop,
  ),
  MenuEntry(
    MenuAction.lockPosition,
    '위치 고정',
    icon: 0xE72E,
    checked: c.settings.widgetLocked,
  ),
  MenuEntry(
    MenuAction.resetSize,
    '크기 초기화',
    icon: 0xE740,
    enabled: !c.settings.widgetLocked,
  ),
];

/// The widget's right-click menu.
/// A chosen item as it is to be run: [turnOn] is the target of an on/off
/// item (null for the others).
typedef MenuChoice = ({MenuAction action, bool? turnOn});

const _widgetOnly = {
  MenuAction.showWeekly,
  MenuAction.pinDesktop,
  MenuAction.pinTop,
  MenuAction.lockPosition,
  MenuAction.resetSize,
};

/// What [action], chosen from the menu built from [shown], does [now].
///
/// On/off items do what the menu showed (an alert pause that ran out while
/// the menu was open is not started again by "알림 켜기"); an item that no
/// longer applies (a widget item after the mode changed, reset size once
/// the position is locked, statistics once turned off) does nothing: null.
MenuChoice? menuChoice(MenuAction action, MenuContext shown, MenuContext now) {
  if (_widgetOnly.contains(action) &&
      (shown.mode != WindowMode.widget || now.mode != WindowMode.widget)) {
    return null;
  }
  return switch (action) {
    MenuAction.mute => (action: action, turnOn: !shown.muted),
    MenuAction.lockPosition => (
      action: action,
      turnOn: !shown.settings.widgetLocked,
    ),
    MenuAction.showRemaining => (
      action: action,
      turnOn: !shown.settings.showRemaining,
    ),
    MenuAction.showWeekly => (
      action: action,
      turnOn: shown.settings.widgetPeriod != WidgetPeriod.weekly,
    ),
    MenuAction.resetSize when now.settings.widgetLocked => null,
    MenuAction.openStats when !now.settings.statsEnabled => null,
    _ => (action: action, turnOn: null),
  };
}

List<MenuEntry> widgetMenu(MenuContext c) => [
  if (c.offeredVersion != null) ...[_install(c), const MenuEntry.separator()],
  _refresh,
  const MenuEntry.separator(),
  _remaining(c),
  _mute(c),
  const MenuEntry.separator(),
  ..._widgetGroup(c),
  const MenuEntry.separator(),
  _dashboard,
  _quit,
];

/// The tray icon's right-click menu: a header (name, version, one usage
/// line per shown service), the update when ready, where to go, the widget
/// group (only in widget mode: elsewhere it would change a window that is
/// not there, so it is left out rather than shown disabled), display and
/// alerts, 종료.
List<MenuEntry> trayMenu(MenuContext c) {
  final s = c.settings;
  return [
    MenuEntry.header('토큰모리 ${c.appVersion}', isTitle: true),
    for (final id in s.visibleProviders)
      MenuEntry.header(trayUsageLine(id, c.snapshots[id], c.now, s)),
    const MenuEntry.separator(),
    if (c.offeredVersion != null) ...[_install(c), const MenuEntry.separator()],
    if (c.mode == WindowMode.widget)
      _dashboard
    else ...[
      if (!c.windowShown) _dashboard,
      _toWidget,
    ],
    _refresh,
    if (s.statsEnabled) _stats,
    _settings,
    const MenuEntry.separator(),
    if (c.mode == WindowMode.widget) ...[
      ..._widgetGroup(c),
      const MenuEntry.separator(),
    ],
    _remaining(c),
    _mute(c),
    const MenuEntry.separator(),
    _quit,
  ];
}

/// A short usage line for the tray menu: "Claude 42% · 2시간 31분" (the
/// shortest window and its reset), "DeepSeek ¥12.30" (a balance), or
/// "Codex · 로그인이 필요해요".
String trayUsageLine(
  ProviderId id,
  ProviderSnapshot? snap,
  DateTime now,
  Settings settings,
) {
  final name = providerName(id);
  if (snap == null) return '$name · 불러오는 중';
  final readable =
      snap.status == SnapshotStatus.ok || snap.status == SnapshotStatus.stale;
  if (readable && snap.balances.isNotEmpty) {
    return [
      name,
      for (final b in snap.balances) balanceAmount(b.currency, b.total),
    ].join(' ');
  }
  final w = readable ? selectRings(snap.windows).outer : null;
  if (w == null) {
    return '$name · ${statusCopy(snap, now)?.title ?? '사용량을 못 읽었어요'}';
  }
  final pct = percentText(w.usedPercent, showRemaining: settings.showRemaining);
  final left = formatCountdown(w.resetAt, now);
  return left.isEmpty ? '$name $pct' : '$name $pct · $left';
}
