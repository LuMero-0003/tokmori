import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../shared/app_menu.dart' show MenuEntry;
import 'window_geometry.dart';

/// Tokenmori's own Apps & features entry, written by its installer.
typedef UninstallEntry = ({String location, String version});

/// The Windows runner's `tokmori/window` channel (see
/// `windows/runner/flutter_window.cpp`).
///
/// The runner turns every WM_CLOSE into [onCloseRequested] and only lets the
/// window close after [quit]. A second app launch arrives as
/// [onShowDashboard]. The runner starts with its window hidden: Dart shows
/// it once the first frame of the saved mode is drawn ([waitForFrame]), or
/// through [show] when the window cannot be controlled otherwise.
class NativeShell {
  NativeShell({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('tokmori/window');

  final MethodChannel _channel;

  void listen({
    required Future<void> Function() onCloseRequested,
    required Future<void> Function() onShowDashboard,
    Future<void> Function()? onQuitRequested,
    void Function(bool reduce)? onReduceMotionChanged,
    void Function(bool maximized)? onMaximizedChanged,
    void Function(CaptionButtonState state)? onMaxButton,
    void Function()? onDisplayChanged,
    void Function(UserPlacement placement)? onUserPlaced,
    void Function()? onWindowNormal,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'closeRequested':
          await onCloseRequested();
        case 'showDashboard':
          await onShowDashboard();
        case 'quitRequested':
          // Without a handler the runner closes the window itself.
          if (onQuitRequested == null) {
            throw MissingPluginException('tokmori/window: quitRequested');
          }
          await onQuitRequested();
        case 'reduceMotionChanged':
          onReduceMotionChanged?.call(call.arguments == true);
        case 'maximizedChanged':
          onMaximizedChanged?.call(call.arguments == true);
        case 'displayChanged':
          onDisplayChanged?.call();
        case 'userPlaced':
          final args = call.arguments;
          onUserPlaced?.call((
            moved: args is Map && args['moved'] == true,
            geometry: args is Map
                ? WindowGeometry.fromMap(args['geometry'])
                : null,
          ));
        case 'windowNormal':
          onWindowNormal?.call();
        case 'maxButton':
          onMaxButton?.call(switch (call.arguments) {
            'hover' => CaptionButtonState.hover,
            'pressed' => CaptionButtonState.pressed,
            _ => CaptionButtonState.none,
          });
        default:
          throw MissingPluginException('tokmori/window: ${call.method}');
      }
    });
  }

  /// The runner's top-level window handle, or null when there is no runner.
  Future<int?> windowHandle() async {
    try {
      return await _channel.invokeMethod<int>('hwnd');
    } on MissingPluginException {
      return null;
    }
  }

  /// Whether Windows "animation effects" are off; false without a runner.
  Future<bool> reduceMotion() async {
    try {
      return await _channel.invokeMethod<bool>('reduceMotion') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Completes once the runner has drawn the next frame (at most
  /// [timeout]; false when it timed out or there is no runner).
  Future<bool> waitForFrame({
    Duration timeout = const Duration(milliseconds: 400),
  }) async {
    try {
      await _channel.invokeMethod<void>('waitForFrame').timeout(timeout);
      return true;
    } on MissingPluginException {
      return false;
    } on TimeoutException {
      return false;
    }
  }

  /// Sets the window frame, which the runner owns (`ApplyFrame` in
  /// flutter_window.cpp): the dashboard's caption is drawn by Flutter and
  /// the area [caption] (logical px, minus [captionLeftInset] and
  /// [captionRightInset] for buttons) drags the window; the widget is a
  /// frameless, transparent popup whose edges resize it when [resizable].
  Future<void> setFrame(FrameSpec spec, {bool force = false}) async {
    try {
      await _channel.invokeMethod<void>('setFrame', {
        ...spec.toMap(),
        'force': force,
      });
    } on MissingPluginException {
      stderr.writeln('window: no runner to set the frame');
    }
  }

  /// Opens the runner's themed popup menu at the pointer and completes
  /// with the chosen item's id, null when it was dismissed, or
  /// [popupNotShown] when it was not shown (Windows did not let it open,
  /// it could not be drawn or fit, or the call itself failed). [tray]:
  /// placed for the tray icon (away from the taskbar, see
  /// `popup_place.h`), anchored on the icon [trayIcon] (the tray plugin's
  /// id) unless the pointer is on it.
  Future<int?> showMenu(
    List<PopupItem> items,
    PopupTheme theme, {
    bool reduceMotion = false,
    bool tray = false,
    int? trayIcon,
  }) async {
    try {
      return await _channel.invokeMethod<int>('showMenu', {
        'items': [for (final i in items) i.toMap()],
        ...theme.toMap(),
        'reduceMotion': reduceMotion,
        'anchor': tray ? 'tray' : 'pointer',
        'trayIcon': ?trayIcon,
      });
    } on MissingPluginException {
      return popupNotShown;
    } on PlatformException catch (e) {
      stderr.writeln('menu: not shown (${e.code})');
      return popupNotShown;
    }
  }

  /// The Windows startup entry: its Run command and whether Windows allows
  /// it (null: never recorded, which Windows treats as allowed). Null
  /// without a runner.
  Future<({String? command, bool? approved})?> startupEntry() async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('startupEntry');
      if (m == null) return null;
      final command = m['command'];
      final approved = m['approved'];
      return (
        command: command is String ? command : null,
        approved: approved is bool ? approved : null,
      );
    } on MissingPluginException {
      return null;
    }
  }

  /// Writes the startup command; [approve] also switches it on in Windows.
  Future<bool> setStartupEntry(String command, {required bool approve}) async {
    try {
      return await _channel.invokeMethod<bool>('setStartupEntry', {
            'command': command,
            'approve': approve,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Tokenmori's own Apps & features entry (installer AppId), or null.
  Future<UninstallEntry?> uninstallEntry() async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>(
        'uninstallEntry',
      );
      if (m == null) return null;
      return (
        location: '${m['location'] ?? ''}',
        version: '${m['version'] ?? ''}',
      );
    } on MissingPluginException {
      return null;
    }
  }

  /// Sets DisplayVersion of the app's existing Apps & features entry.
  Future<bool> setUninstallVersion(String version) async {
    try {
      return await _channel.invokeMethod<bool>(
            'setUninstallVersion',
            version,
          ) ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> removeStartupEntry() async {
    try {
      return await _channel.invokeMethod<bool>('removeStartupEntry') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Whether Windows holds the window as snapped (arranged). False when
  /// the runner cannot say.
  Future<bool> windowArranged() async {
    try {
      final state = await _channel.invokeMapMethod<String, Object?>(
        'windowState',
      );
      return state?['arranged'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      stderr.writeln('window: state not read: ${e.code}');
      return false;
    }
  }

  /// Makes the hidden window's restore rect its current rect when Windows
  /// still holds it snapped or maximized (the runner's `PlacementAt`).
  Future<void> syncPlacement() => _command('syncPlacement');

  /// The monitors (enumerated now) and the window, read together; null
  /// without a runner or when its answer is not one.
  Future<WindowGeometry?> geometry() async {
    try {
      return WindowGeometry.fromMap(
        await _channel.invokeMethod<Object?>('geometry'),
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      stderr.writeln('window: geometry not read: ${e.code}');
      return null;
    }
  }

  /// Places the window so that its visible rect (physical px) is
  /// [visible], with the insets of the monitor it lands on; whether it got
  /// there, and its visible rect. Not ok without a runner.
  Future<PlaceResult> placeVisible(Rect visible) async {
    try {
      final got = await _channel.invokeMapMethod<String, Object?>(
        'placeVisible',
        {
          'l': visible.left,
          't': visible.top,
          'r': visible.right,
          'b': visible.bottom,
        },
      );
      if (got == null) return (ok: false, visible: null);
      double at(String k) => (got[k] as num).toDouble();
      return (
        ok: got['ok'] == true,
        visible: Rect.fromLTRB(at('l'), at('t'), at('r'), at('b')),
      );
    } on MissingPluginException {
      return (ok: false, visible: null);
    } on PlatformException catch (e) {
      stderr.writeln('window: not placed: ${e.code}');
      return (ok: false, visible: null);
    }
  }

  Future<void> minimize() => _command('minimize');

  /// Maximizes, or restores a maximized window.
  Future<void> toggleMaximize() => _command('toggleMaximize');

  Future<void> _command(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      stderr.writeln('window: no runner for $method');
    }
  }

  /// Starts pat [index] of the petting sound, or stops it (null). False
  /// when it cannot be played (no runner, file missing or unplayable).
  Future<bool> petSound(int? index) async {
    try {
      return await _channel.invokeMethod<bool>('petSound', index) ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Shows the runner's window directly (used when nativeapi cannot find
  /// it, so the app is never left invisible).
  Future<void> show() async {
    try {
      await _channel.invokeMethod<void>('show');
    } on MissingPluginException {
      stderr.writeln('window: no runner to show the window');
    }
  }

  /// Closes the window for real, which ends the process. Without a runner
  /// (or if the call fails) the process exits directly.
  Future<void> quit() async {
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('quit');
    } on MissingPluginException {
      exit(0);
    } on PlatformException catch (e) {
      stderr.writeln('quit: runner refused (${e.code})');
      exit(0);
    }
  }
}

/// Hover / press of the dashboard's maximize button, which the runner
/// tracks (Windows 11 Snap Layouts need it to be a non-client button).
enum CaptionButtonState { none, hover, pressed }

/// The maximize button's area in logical px: its right edge's distance
/// from the window's right edge, its top, width and height.
typedef ButtonArea = ({double right, double top, double width, double height});

/// The window frame the runner applies (see [NativeShell.setFrame]).
class FrameSpec {
  const FrameSpec.dashboard({
    required this.dark,
    this.captionHeight = 0,
    this.captionLeftInset = 0,
    this.captionRightInset = 0,
    this.maxButton,
    this.minSize = Size.zero,
    this.snapEdges = true,
  }) : widget = false,
       resizable = true,
       aspect = 0,
       maxSize = Size.zero,
       shapeWidth = 0,
       shapeInset = 0,
       shapeRadius = 0;

  const FrameSpec.widget({
    required this.dark,
    required this.resizable,
    required this.aspect,
    required this.minSize,
    required this.maxSize,
    this.shapeWidth = 0,
    this.shapeInset = 0,
    this.shapeRadius = 0,
    this.snapEdges = true,
  }) : widget = true,
       captionHeight = 0,
       captionLeftInset = 0,
       captionRightInset = 0,
       maxButton = null;

  final bool widget;
  final bool dark;
  final double captionHeight;
  final double captionLeftInset;
  final double captionRightInset;

  /// Where the dashboard's maximize button is; null when it is not shown.
  final ButtonArea? maxButton;
  final bool resizable;
  final double aspect;
  final Size minSize;
  final Size maxSize;

  /// The widget's visible card at its design width: inset from the edge
  /// and corner radius. The runner scales them to the window and resizes
  /// only along that outline.
  final double shapeWidth;
  final double shapeInset;
  final double shapeRadius;

  /// Dragging (and resizing the widget) sticks to the work areas' edges.
  final bool snapEdges;

  Map<String, Object> toMap() => {
    'mode': widget ? 'widget' : 'dashboard',
    'dark': dark,
    'captionHeight': captionHeight,
    'captionLeftInset': captionLeftInset,
    'captionRightInset': captionRightInset,
    'maxButtonRight': maxButton?.right ?? 0,
    'maxButtonTop': maxButton?.top ?? 0,
    'maxButtonWidth': maxButton?.width ?? 0,
    'maxButtonHeight': maxButton?.height ?? 0,
    'resizable': resizable,
    'aspect': aspect,
    'minWidth': minSize.width,
    'minHeight': minSize.height,
    'maxWidth': maxSize.width,
    'maxHeight': maxSize.height,
    'shapeWidth': shapeWidth,
    'shapeInset': shapeInset,
    'shapeRadius': shapeRadius,
    'snapEdges': snapEdges,
  };

  @override
  bool operator ==(Object other) =>
      other is FrameSpec &&
      other.widget == widget &&
      other.dark == dark &&
      other.captionHeight == captionHeight &&
      other.captionLeftInset == captionLeftInset &&
      other.captionRightInset == captionRightInset &&
      other.maxButton == maxButton &&
      other.resizable == resizable &&
      other.aspect == aspect &&
      other.minSize == minSize &&
      other.maxSize == maxSize &&
      other.shapeWidth == shapeWidth &&
      other.shapeInset == shapeInset &&
      other.shapeRadius == shapeRadius &&
      other.snapEdges == snapEdges;

  @override
  int get hashCode => Object.hash(
    widget,
    dark,
    captionHeight,
    captionLeftInset,
    captionRightInset,
    maxButton,
    resizable,
    aspect,
    minSize,
    maxSize,
    shapeWidth,
    shapeInset,
    shapeRadius,
    snapEdges,
  );
}

/// [NativeShell.showMenu]: the menu could not be shown (`kPopupNotShown`).
const popupNotShown = -2;

/// One row of the runner's popup menu.
class PopupItem {
  const PopupItem(
    this.id,
    this.label, {
    this.icon = 0,
    this.checked = false,
    this.enabled = true,
  }) : separator = false,
       header = 0;
  const PopupItem.separator()
    : id = -1,
      label = '',
      icon = 0,
      checked = false,
      enabled = false,
      separator = true,
      header = 0;

  /// A row of the shared menu model ([MenuEntry]).
  PopupItem.of(MenuEntry e)
    : id = e.action?.id ?? -1,
      label = e.label,
      icon = e.icon,
      checked = e.checked,
      enabled = e.enabled,
      separator = e.isSeparator,
      header = e.isHeader ? (e.isTitle ? 1 : 2) : 0;

  /// Text that is not an action: 1 a title line, 2 a detail line.
  final int header;

  final int id;
  final String label;

  /// Segoe Fluent Icons code point; 0 for none.
  final int icon;
  final bool checked;
  final bool separator;

  /// False: shown muted and cannot be chosen.
  final bool enabled;

  Map<String, Object> toMap() => {
    'id': id,
    'label': label,
    'icon': icon,
    'checked': checked,
    'separator': separator,
    'disabled': !enabled,
    'header': header,
  };
}

/// Colours of the runner's popup menu (ARGB).
class PopupTheme {
  const PopupTheme({
    required this.background,
    required this.text,
    required this.muted,
    required this.hover,
    required this.accent,
    required this.border,
    required this.shadow,
  });

  final Color background, text, muted, hover, accent, border, shadow;

  Map<String, Object> toMap() => {
    'background': background.toARGB32(),
    'text': text.toARGB32(),
    'muted': muted.toARGB32(),
    'hover': hover.toARGB32(),
    'accent': accent.toARGB32(),
    'border': border.toARGB32(),
    'shadow': shadow.toARGB32(),
  };
}
