// Tests of FrameGate (runner/frame_gate.h): which frame waits a drawn frame
// completes, and when a shown window must be painted again.
#include <cstdio>
#include <cstdlib>

#include "frame_gate.h"

static int failures = 0;
#define CHECK(cond)                                              \
  do {                                                           \
    if (!(cond)) {                                               \
      std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); \
      ++failures;                                                \
    }                                                            \
  } while (0)

// Start: the frame requested at creation draws before Dart shows the
// window: nothing to repaint.
static void FrameBeforeShow() {
  FrameGate g;
  const auto boot = g.Request();
  const auto wait = g.Request();
  CHECK(!g.Drawn(boot));
  CHECK(!g.IsDone(wait));
  CHECK(!g.Drawn(wait));
  CHECK(g.IsDone(wait));
  CHECK(!g.Shown());
}

// I2: a frame message from an older request does not complete a newer
// wait.
static void StaleFrameDoesNotCompleteNewWait() {
  FrameGate g;
  const auto old_wait = g.Request();
  const auto new_wait = g.Request();
  g.Drawn(old_wait);
  CHECK(g.IsDone(old_wait));
  CHECK(!g.IsDone(new_wait));
  g.Drawn(new_wait);
  CHECK(g.IsDone(new_wait));
}

// I1: Dart's wait timed out and it showed the window itself (the normal
// start and every mode switch): the late frame repaints it, once.
static void ShownBeforeFrameRepaintsOnLateFrame() {
  FrameGate g;
  const auto boot = g.Request();
  const auto wait = g.Request();
  CHECK(g.Shown());
  // An older frame still does not count as the shown content.
  CHECK(!g.Drawn(boot));
  CHECK(g.Drawn(wait));
  CHECK(!g.Drawn(wait));
  CHECK(!g.Shown());
}

// The fallback timer shows the window before Dart asked for anything.
static void FallbackShowBeforeAnyWait() {
  FrameGate g;
  const auto boot = g.Request();
  CHECK(g.Shown());
  CHECK(g.Drawn(boot));
}

// Shown again (hidden, then shown) while the same frame is still due:
// still one repaint.
static void ShownTwiceOneRepaint() {
  FrameGate g;
  const auto wait = g.Request();
  CHECK(g.Shown());
  CHECK(g.Shown());
  CHECK(g.Drawn(wait));
  CHECK(!g.Drawn(wait));
}

// A newer wait while a repaint is pending: the repaint waits for that
// newer frame (what is shown then).
static void NewerWaitMovesRepaint() {
  FrameGate g;
  const auto first = g.Request();
  CHECK(g.Shown());
  const auto second = g.Request();
  CHECK(!g.Drawn(first));
  CHECK(g.Drawn(second));
}

// Frames out of order (a newer message handled first) never go back.
static void OutOfOrderFrames() {
  FrameGate g;
  const auto a = g.Request();
  const auto b = g.Request();
  g.Drawn(b);
  g.Drawn(a);
  CHECK(g.IsDone(a));
  CHECK(g.IsDone(b));
  CHECK(!g.Shown());
}

// Generations that were never requested (a garbled message) are ignored.
static void UnknownGenerationIgnored() {
  FrameGate g;
  const auto wait = g.Request();
  CHECK(g.Shown());
  CHECK(!g.Drawn(wait + 5));
  CHECK(!g.IsDone(wait));
  CHECK(g.Drawn(wait));
}

int PopupNavTests();
int PopupPlaceTests();
int PopupFitTests();
int WindowStateTests();
int WidgetHitTests();
int WidgetMaxTrackTests();
int WidgetSizingTests();
int WidgetReachableTests();
int WidgetDpiTests();
int EdgeSnapTests();
int DisplayGeometryTests();
int ModulePathTests();

int main() {
  FrameBeforeShow();
  StaleFrameDoesNotCompleteNewWait();
  ShownBeforeFrameRepaintsOnLateFrame();
  FallbackShowBeforeAnyWait();
  ShownTwiceOneRepaint();
  NewerWaitMovesRepaint();
  OutOfOrderFrames();
  UnknownGenerationIgnored();
  failures += PopupNavTests();
  failures += PopupPlaceTests();
  failures += PopupFitTests();
  failures += WindowStateTests();
  failures += WidgetHitTests();
  failures += WidgetMaxTrackTests();
  failures += WidgetSizingTests();
  failures += WidgetReachableTests();
  failures += WidgetDpiTests();
  failures += EdgeSnapTests();
  failures += DisplayGeometryTests();
  failures += ModulePathTests();
  if (failures) {
    std::printf("%d check(s) failed\n", failures);
    return EXIT_FAILURE;
  }
  std::printf("runner_tests: all checks passed\n");
  return EXIT_SUCCESS;
}
