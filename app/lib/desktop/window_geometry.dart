import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../settings.dart';

/// The widget's default size, limits and proportions (window, logical px).
const widgetSize = Size(320, 120);
const widgetMinSize = Size(240, 90);
// Twice the first 640x240; the runner also keeps it within the monitor's
// work area.
const widgetMaxSize = Size(1280, 480);
const widgetAspect = 320 / 120;

/// The widget's card is inset from its window by this share of the
/// window's width on every side (WidgetLayout.outer at [widgetSize]).
const widgetInsetRatio = 4 / 320;
const dashboardSize = Size(900, 560);
const dashboardMinSize = Size(640, 420);

/// One monitor as the runner enumerated it just now: its rect and work
/// area in physical screen px, its DPI and whether it is the primary.
@immutable
class MonitorInfo {
  const MonitorInfo({
    required this.frame,
    required this.work,
    required this.dpi,
    this.primary = false,
  });

  final Rect frame;
  final Rect work;
  final int dpi;
  final bool primary;

  double get scale => dpi / 96;
}

/// The window as the runner sees it, in physical screen px: its rect, its
/// visible rect (the widget's card; the dashboard without its invisible
/// borders) and its state.
@immutable
class WindowInfo {
  const WindowInfo({
    required this.outer,
    required this.visibleRect,
    this.dpi = 96,
    this.visible = true,
    this.minimized = false,
    this.maximized = false,
    this.arranged = false,
    this.inMoveLoop = false,
  });

  final Rect outer;
  final Rect visibleRect;
  final int dpi;
  final bool visible;
  final bool minimized;
  final bool maximized;

  /// Aero-snapped (half, quarter or vertical).
  final bool arranged;

  /// Being dragged or resized by the user right now (a move-size loop):
  /// no placement of ours until it ends.
  final bool inMoveLoop;

  /// Placed by Windows' own arrangement, not at a rect of its own.
  bool get managed => minimized || maximized || arranged;
}

/// One reading of the monitors and the window, taken together.
@immutable
class WindowGeometry {
  WindowGeometry({required List<MonitorInfo> monitors, required this.window})
    : monitors = sortedMonitors(monitors);

  /// Sorted by their top left ([sortedMonitors]).
  final List<MonitorInfo> monitors;
  final WindowInfo window;

  /// Monitors to place against: at least one, none without a size (there
  /// can be none, or empty ones, while Windows reconfigures).
  bool get usable =>
      monitors.isNotEmpty &&
      monitors.every(
        (m) =>
            m.dpi > 0 &&
            m.frame.width > 0 &&
            m.frame.height > 0 &&
            m.work.width > 0 &&
            m.work.height > 0,
      );

  String get layoutKey => layoutKeyOf(monitors);

  static Rect _rect(Map<Object?, Object?> m, String p) => Rect.fromLTRB(
    (m['${p}l'] as num).toDouble(),
    (m['${p}t'] as num).toDouble(),
    (m['${p}r'] as num).toDouble(),
    (m['${p}b'] as num).toDouble(),
  );

  /// From the runner's "geometry" answer; null when it is not one.
  static WindowGeometry? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final ms = raw['monitors'];
    final w = raw['window'];
    if (ms is! List || w is! Map) return null;
    try {
      return WindowGeometry(
        monitors: [
          for (final m in ms.cast<Map<Object?, Object?>>())
            MonitorInfo(
              frame: _rect(m, ''),
              work: _rect(m, 'w'),
              dpi: (m['dpi'] as num).toInt(),
              primary: m['primary'] == true,
            ),
        ],
        window: WindowInfo(
          outer: _rect(w, ''),
          visibleRect: _rect(w, 'v'),
          dpi: (w['dpi'] as num).toInt(),
          visible: w['visible'] == true,
          minimized: w['minimized'] == true,
          maximized: w['maximized'] == true,
          arranged: w['arranged'] == true,
          inMoveLoop: w['inMoveLoop'] == true,
        ),
      );
    } on TypeError {
      return null;
    }
  }
}

/// What the runner did with a placement: [ok] when the window is where
/// it was asked to be (its visible rect [visible]); not ok when the target
/// was on no current monitor any more or Windows refused it.
typedef PlaceResult = ({bool ok, Rect? visible});

/// A move or resize the runner saw the user make (a drag or resize ended,
/// or a Windows-key move): [moved] whether the window moved at all,
/// [geometry] the monitors and the window as the user left them.
typedef UserPlacement = ({bool moved, WindowGeometry? geometry});

/// [monitors] by their physical top left: left to right, then top down.
List<MonitorInfo> sortedMonitors(Iterable<MonitorInfo> monitors) =>
    monitors.toList()..sort((a, b) {
      final x = a.frame.left.compareTo(b.frame.left);
      return x != 0 ? x : a.frame.top.compareTo(b.frame.top);
    });

/// A key for the arrangement of the monitors, from their physical rects,
/// DPIs and which is primary, in a fixed order: the same arrangement
/// always gives the same key; another count, place, resolution or scale
/// another one. Work areas are not in it (moving the taskbar keeps the
/// layout), nor anything that names a monitor or the PC.
String layoutKeyOf(Iterable<MonitorInfo> monitors) => [
  for (final m in sortedMonitors(monitors))
    '${m.frame.left.round()},${m.frame.top.round()},'
        '${m.frame.width.round()}x${m.frame.height.round()}'
        '@${m.dpi}dpi${m.primary ? 'p' : ''}',
].join(';');

/// A saved place: the visible rect, in physical px relative to the top
/// left of monitor [monitor] (its index in [WindowGeometry.monitors]),
/// and that monitor's DPI then.
@immutable
class SavedPlace {
  const SavedPlace(this.monitor, this.rect, this.dpi, [this.seq = 0]);

  final int monitor;
  final Rect rect;
  final int dpi;

  /// Saved after every place of its mode with a lower one: which of a
  /// mode's places is its most recent, whatever layout the other mode used
  /// last.
  final int seq;

  /// Its size in logical px.
  Size get logicalSize => rect.size / (dpi / 96);

  List<double> toList() => [
    monitor.toDouble(),
    rect.left,
    rect.top,
    rect.width,
    rect.height,
    dpi.toDouble(),
    seq.toDouble(),
  ];

  /// From [toList] (six values before [seq]); null for anything else.
  static SavedPlace? fromList(List<double>? b) {
    if (b == null || (b.length != 6 && b.length != 7)) return null;
    if (b[0] < 0 || b[0] != b[0].roundToDouble()) return null;
    if (b[3] <= 0 || b[4] <= 0 || b[5] <= 0) return null;
    return SavedPlace(
      b[0].toInt(),
      Rect.fromLTWH(b[1], b[2], b[3], b[4]),
      b[5].round(),
      b.length == 7 ? b[6].round() : 0,
    );
  }
}

/// The index of the monitor [r] overlaps most, or the nearest one.
int monitorIndexFor(Rect r, List<MonitorInfo> monitors) {
  var best = -1;
  var bestArea = 0.0;
  for (var i = 0; i < monitors.length; i++) {
    final o = monitors[i].frame.intersect(r);
    if (o.width <= 0 || o.height <= 0) continue;
    if (o.width * o.height > bestArea) {
      bestArea = o.width * o.height;
      best = i;
    }
  }
  if (best >= 0) return best;
  return nearestIndex(r.center, [for (final m in monitors) m.frame]);
}

/// The index of the rect in [rects] whose centre is nearest [p]; the first
/// when distances cannot be told apart (a point so far off that they
/// overflow). Never -1 for a non-empty list.
int nearestIndex(Offset p, List<Rect> rects) {
  var best = 0;
  var nearest = double.infinity;
  for (var i = 0; i < rects.length; i++) {
    final d = (rects[i].center - p).distance;
    if (d < nearest) {
      nearest = d;
      best = i;
    }
  }
  return best;
}

/// The primary monitor's index (the first when none says so).
int primaryIndex(List<MonitorInfo> monitors) {
  final i = monitors.indexWhere((m) => m.primary);
  return i < 0 ? 0 : i;
}

/// The visible size (logical px) the window in mode [m] has when the user
/// wants [want]: the widget's card at its window's width within
/// [widgetMinSize]..[widgetMaxSize] in proportion, the dashboard never
/// below [dashboardMinSize].
Size visibleLogicalSize(Size want, WindowMode m) {
  if (m == WindowMode.widget) {
    final cardW = want.width.isFinite && want.width > 0
        ? want.width
        : widgetSize.width * (1 - 2 * widgetInsetRatio);
    final w = (cardW / (1 - 2 * widgetInsetRatio))
        .clamp(widgetMinSize.width, widgetMaxSize.width)
        .toDouble();
    return Size(
      w * (1 - 2 * widgetInsetRatio),
      w / widgetAspect - 2 * widgetInsetRatio * w,
    );
  }
  return Size(
    math.max(want.width, dashboardMinSize.width),
    math.max(want.height, dashboardMinSize.height),
  );
}

/// The visible rect (physical px) of the window in mode [m] with its top
/// left at [at] on monitor [mon], at the size the user wants ([want],
/// logical): in its limits ([visibleLogicalSize]), shrunk to the work area
/// when that is smaller (the widget in proportion), fully inside the work
/// area.
Rect fitVisible(Offset at, Size want, WindowMode m, MonitorInfo mon) {
  final logical = visibleLogicalSize(want, m);
  var w = logical.width * mon.scale;
  var h = logical.height * mon.scale;
  final work = mon.work;
  if (m == WindowMode.widget) {
    final k = math.min(1.0, math.min(work.width / w, work.height / h));
    w *= k;
    h *= k;
  }
  // Whole pixels, never past the area (a scaled side can land a hair over
  // it, and work areas need not be whole numbers in tests).
  w = math.min(w.roundToDouble(), work.width.floorToDouble());
  h = math.min(h.roundToDouble(), work.height.floorToDouble());
  final left = at.dx
      .clamp(work.left, math.max(work.left, work.right - w))
      .roundToDouble();
  final top = at.dy
      .clamp(work.top, math.max(work.top, work.bottom - h))
      .roundToDouble();
  return Rect.fromLTWH(left, top, w, h);
}
