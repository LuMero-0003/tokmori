#ifndef RUNNER_FRAME_GATE_H_
#define RUNNER_FRAME_GATE_H_

#include <cstdint>

// Which frames a window has asked for and seen, without any window: the
// runner feeds it events, tests drive it directly
// (windows/runner_tests/frame_gate_test.cpp).
//
// Every frame request ("waitForFrame", the first frame at creation) gets a
// new generation, which the engine's frame callback reports back. A frame
// completes the waits of its generation and older ones only, so a message
// left from an earlier frame cannot release a newer wait. A window shown
// while its latest requested frame is not drawn yet (Dart's wait timed
// out, the fallback timer; e.g. the display was off) is repainted once
// that frame, or a newer one, is drawn.
class FrameGate {
 public:
  using Gen = std::uint64_t;

  // A new frame request; the generation to report in Drawn.
  // A repaint already due waits for this newer frame instead (what the
  // window will show).
  Gen Request() {
    ++requested_;
    if (repaint_after_ != 0) repaint_after_ = requested_;
    return requested_;
  }

  // The frame of |gen| was drawn. True when the window must be repainted
  // now (it was shown before this frame).
  bool Drawn(Gen gen) {
    if (gen == 0 || gen > requested_) return false;
    if (gen > drawn_) drawn_ = gen;
    if (repaint_after_ != 0 && drawn_ >= repaint_after_) {
      repaint_after_ = 0;
      return true;
    }
    return false;
  }

  // Whether the wait of |gen| is over.
  bool IsDone(Gen gen) const { return gen <= drawn_; }

  // The window became visible. True when it shows before the latest
  // requested frame (a repaint is now due when that frame comes).
  bool Shown() {
    if (drawn_ >= requested_) return false;
    repaint_after_ = requested_;
    return true;
  }

 private:
  Gen requested_ = 0;
  Gen drawn_ = 0;
  // Repaint once a frame of at least this generation is drawn; 0 = none.
  Gen repaint_after_ = 0;
};

#endif  // RUNNER_FRAME_GATE_H_
