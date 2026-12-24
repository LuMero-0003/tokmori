import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'mori_manifest.dart';
import 'mori_motion.dart';
import 'mori_lines.dart';
import 'mori_reaction.dart';
import 'mori_sprites.dart';
import 'bubble_tail.dart';
import 'mori_typing.dart';
import 'motion.dart';
import 'provider_meta.dart';
import 'theme.dart';
import 'usage_ring.dart';

/// "Codex 5시간 87% 사용 · 35분 뒤 리셋" for the highest window among
/// readable snapshots ("13% 남음" in remaining mode, "· 이전 값" for a
/// cached value); "아직 사용량을 못 읽었어요" when there is none.
String moriSummary(
  Map<ProviderId, ProviderSnapshot> snaps,
  DateTime now, {
  bool showRemaining = false,
}) {
  ProviderSnapshot? best;
  UsageWindow? top;
  for (final id in ProviderId.values) {
    final s = snaps[id];
    if (s == null ||
        (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale)) {
      continue;
    }
    for (final w in s.windows) {
      if (top == null || w.usedPercent > top.usedPercent) {
        top = w;
        best = s;
      }
    }
  }
  if (top == null || best == null) return '아직 사용량을 못 읽었어요';
  final pct = percentText(top.usedPercent, showRemaining: showRemaining);
  final parts = [
    '${providerName(best.provider)} ${top.label} $pct '
        '${showRemaining ? '남음' : '사용'}',
    if (showsStale(best, now)) '이전 값',
  ];
  final left = formatCountdown(top.resetAt, now);
  if (left == resetSoonText) {
    parts.add('곧 리셋');
  } else if (left == resetPassedText) {
    parts.add(left);
  } else if (left.isNotEmpty) {
    parts.add('$left 뒤 리셋');
  }
  return parts.join(' · ');
}

/// Fetch time of the newest successful snapshot, or null. Passed to
/// [Mori.lookUpKey] so Mori glances at the panels when new data lands.
DateTime? latestFetch(Iterable<ProviderSnapshot> snaps) {
  DateTime? out;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok) continue;
    if (out == null || s.fetchedAt.isAfter(out)) out = s.fetchedAt;
  }
  return out;
}

/// Something for Mori to say now: a card's usage the user clicked for
/// ([userAsked]), or an idle line, which never covers what the user asked
/// for. A new [id] says it again.
@immutable
class MoriSay {
  const MoriSay(this.id, this.text, {this.userAsked = false});
  final int id;
  final String text;
  final bool userAsked;
}

/// Mori the hamster, a pixel-art sprite driven by [MoriMotion]. With [roam]
/// it walks left and right along the bottom of its box and stands, blinks,
/// fidgets and looks up in between; asleep it naps in the right corner.
/// Without [roam] it stays put but keeps its idle moves. Tap shows
/// [summary].
class Mori extends StatefulWidget {
  const Mori({
    super.key,
    required this.stage,
    required this.summary,
    this.height = 64,
    this.roam = true,
    this.bubbleRoom = false,
    this.opacity = 1,
    this.lookUpKey,
    this.reaction,
    this.say,
    this.pokeLine,
    this.petLine,
    this.petSound,
    this.manifest,
    this.random,
  });

  final MoriStage stage;
  final String summary;
  final double height;
  final bool roam;

  /// The bubble has room of its own above Mori, in the page's layout, and
  /// covers nothing: always one line's, more while it says more. Mori is
  /// then as much taller than [height]. Otherwise the bubble floats over
  /// the page. With [roam] only.
  final bool bubbleRoom;

  /// Of Mori alone, not of the bubble.
  final double opacity;

  /// Changes whenever new usage data arrives; each change makes Mori look
  /// up at the panels (see [latestFetch]).
  final Object? lookUpKey;

  /// A new reaction (see [MoriReactions]) shows in the speech bubble for a
  /// moment, unless the user has the summary open.
  final MoriReaction? reaction;

  /// See [MoriSay].
  final MoriSay? say;

  /// The extra line under the summary for the n-th quick tap on Mori
  /// (see [MoriChatter.pokeLine]); null for none.
  final String? Function(int taps)? pokeLine;

  /// Set: a right click pets Mori ([MoriPet]) and Mori then says this.
  /// Null (the widget, whose right click opens its menu): no petting.
  final String Function()? petLine;

  /// The petting sound; null for none.
  final MoriPetSound? petSound;

  /// Sprite manifest; defaults to the one [MoriSprites.load] read at
  /// startup (loaded on demand if it has not been).
  final MoriManifest? manifest;

  /// For tests.
  final math.Random? random;

  @override
  State<Mori> createState() => _MoriState();
}

/// Plays the petting easter egg's pats (pat_0 … pat_5, 200 ms each).
abstract interface class MoriPetSound {
  /// Starts pat [index] (cutting one still playing); false when it cannot
  /// be played.
  Future<bool> play(int index);
  void stop();
}

/// Petting Mori (the "PetPet" meme): each pat is one hand loop of
/// [frames] frames over Mori's head, Mori squashed in time, and one pat
/// sound starting with it. A right click pats once; held, the pats go on
/// back to back; quick clicks pat at their own pace. After [settle]
/// without a pat the pats start from the first sound again and Mori says
/// a happy line.
abstract final class MoriPet {
  static const frames = 5;
  static const frameTime = Duration(milliseconds: 40);

  /// One pat: a hand loop, and the length of each pat sound.
  static const pat = Duration(milliseconds: 40 * frames);

  /// The pat sounds, played in turn (a little melody while held).
  static const sounds = 6;

  /// No pat for this long: petting is over.
  static const settle = Duration(milliseconds: 600);

  /// Height per frame, feet on the ground; the width grows by half of the
  /// lost height.
  static const squashY = [1.0, 0.92, 0.85, 0.90, 0.97];
  static double squashX(int frame) => 1 + (1 - squashY[frame]) / 2;

  /// The hand, 32x32 art pixels, drawn for Mori facing right.
  static String hand(int frame) => 'assets/pet/hand_$frame.png';
}

class _MoriState extends State<Mori>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;

  /// The last tick's frame time (null: the next tick starts the clock).
  Duration? _lastStamp;

  /// A walk between two drawing changes: the ticker sleeps until just
  /// before the next sprite or physical pixel change.
  Timer? _glide;

  /// After a glide pause: how long the first tick may cover, the pause
  /// expected from the last frame (null otherwise). A late timer or a
  /// stalled frame never adds more than the usual step to that.
  double? _resumeMs;

  /// Physical pixels per art pixel in the last build.
  double _pxPerArt = 1;

  /// How long before a due change the ticker wakes, so the change still
  /// shows on the first frame past it (the timer may fire ~2 ms late).
  static const _glideEarlyMs = 4.0;
  MoriMotion? _motion;
  bool _reduced = false;
  final _bubble = OverlayPortalController();

  /// [Mori.bubbleRoom]: the bubble is up.
  bool _inRoom = false;
  final _spriteKey = GlobalKey();

  bool get _showing => widget.bubbleRoom ? _inRoom : _bubble.isShowing;

  void _showOverlay() {
    if (!widget.bubbleRoom) return _bubble.show();
    setState(() => _inRoom = true);
  }

  Timer? _bubbleTimer;

  /// Next sprite change of a standing or sleeping Mori (no ticker then).
  Timer? _wake;
  Timer? _reactionDelay;
  final _precached = <MoriStage>{};

  /// Bubble in (opacity 0→1, y +4→0) and out (1→0, 0→+2).
  late final AnimationController _bubbleAnim = AnimationController(
    vsync: this,
    duration: Motion.base,
    reverseDuration: Motion.fast,
  );

  /// What the bubble says: null for the summary, else a reaction or a
  /// [MoriSay] line.
  String? _shownText;
  IconData? _shownIcon;

  /// A second line under the summary (quick repeated taps).
  String? _extra;

  /// Typing the bubble ([MoriTyping]): steps done of [_typeSteps], by a
  /// timer per step (no frames in between); the first [_typedFrom]
  /// letters were said already and show at once.
  final _typedSteps = ValueNotifier<int>(1);
  int _typeSteps = 1;
  int _typedFrom = 0;
  Timer? _typing;

  /// Petting: the hand's frame (null: not petting), by a timer per frame.
  int? _petFrame;
  Timer? _pet;

  /// The right button is down on Mori: the pats go on.
  bool _petHeld = false;

  /// The next pat sound; back to 0 once petting is over.
  int _petSound = 0;

  /// Ends petting [MoriPet.settle] after the last pat.
  Timer? _petOver;

  /// The window is hidden or the app paused (app lifecycle): no timers,
  /// no sound, no bubble until it is back. Frames stop then, so this
  /// cannot wait for TickerMode to reach Mori through a rebuild.
  bool _suspended = false;

  /// Counts what the user asked Mori to say (a click, a card); a petting
  /// line never replaces something asked for after the last pat.
  int _asks = 0;
  int _asksAtPat = 0;

  /// How long the bubble stays once typed.
  Duration _hold = Duration.zero;
  bool _hovered = false;
  bool _userOpened = false;

  /// When the user last opened the bubble (tap or card click); idle lines
  /// wait a while after it.
  DateTime? _userAt;
  static const _idleAfterUser = Duration(seconds: 12);

  /// How long a bubble stays once the pointer left it.
  static const _afterHover = Duration(seconds: 2);
  final _taps = <DateTime>[];
  final _focus = FocusNode(debugLabel: 'Mori');

  /// Longest step of the animation clock: a ticker muted while the window
  /// was hidden resumes where it stopped instead of jumping ahead.
  static const _maxStepMs = 100.0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    WidgetsBinding.instance.addObserver(this);
    _suspended = _hiddenStates.contains(WidgetsBinding.instance.lifecycleState);
    final m = widget.manifest ?? MoriSprites.manifest;
    if (m != null) _motion = _makeMotion(m);
  }

  MoriMotion _makeMotion(MoriManifest m) => MoriMotion(
    manifest: m,
    stage: widget.stage,
    roam: widget.roam,
    random: widget.random,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Hidden window: no bubble, no pending timers; nothing replays later.
    _tickerOff = !TickerMode.valuesOf(context).enabled;
    if (_tickerOff) {
      _stopBubbleTimers();
      _cancelPet();
      // The overlay cannot be hidden during the build: right after it.
      scheduleMicrotask(() {
        if (mounted && _tickerOff) _closeBubble(now: true);
      });
    }
    if (_motion == null) {
      MoriSprites.load(DefaultAssetBundle.of(context)).then((m) {
        if (!mounted || m == null || _motion != null) return;
        setState(() => _motion = _makeMotion(m));
        _precache(widget.stage);
        _syncTicker();
      });
    }
    _precache(widget.stage);
    _syncTicker();
  }

  @override
  void didUpdateWidget(Mori old) {
    super.didUpdateWidget(old);
    final m = _motion;
    if (m != null) {
      m.setStage(widget.stage);
      m.roam = widget.roam;
      if (widget.lookUpKey != old.lookUpKey && widget.lookUpKey != null) {
        m.requestLookUp();
      }
    }
    final r = widget.reaction;
    if (r != null && r.id != old.reaction?.id) _scheduleReaction(r);
    final say = widget.say;
    if (say != null && say.id != old.say?.id) {
      // Not during build: opening the bubble shows an overlay.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(widget.say, say)) _onSay(say);
      });
    }
    if (widget.stage != old.stage) _precache(widget.stage);
    _syncTicker();
  }

  bool _handsCached = false;

  void _precache(MoriStage stage) {
    final m = _motion?.manifest;
    if (m != null && widget.petLine != null && !_handsCached) {
      _handsCached = true;
      for (var i = 0; i < MoriPet.frames; i++) {
        final hand = ResizeImage(
          AssetImage(MoriPet.hand(i)),
          width: m.frameSize,
          height: m.frameSize,
        );
        // A missing hand is reported, not fatal: it draws as empty.
        unawaited(precacheImage(hand, context));
      }
    }
    if (m == null || !_precached.add(stage)) return;
    for (final f in m.files(stage).toSet()) {
      unawaited(precacheImage(MoriSprites.image(f, m.frameSize), context));
    }
  }

  /// Walking: a frame every vsync for the glide. Standing or asleep: no
  /// frames at all, one timer for the next sprite change. Hidden window
  /// (TickerMode off) or reduced motion: neither.
  void _syncTicker() {
    final m = _motion;
    // Petted: Mori holds still.
    final run =
        m != null &&
        !_reduced &&
        _petFrame == null &&
        !_suspended &&
        TickerMode.valuesOf(context).enabled;
    if (!run || m.walking) {
      _wake?.cancel();
      _wake = null;
    }
    if (!run || !m.walking) {
      _cancelGlide();
    }
    if (run && m.walking) {
      // Asleep until its next change: the glide timer wakes it.
      if (_glide != null) return;
      if (!_ticker.isActive) {
        _lastStamp = null;
        _ticker.start();
      }
      return;
    }
    if (_ticker.isActive) _ticker.stop();
    if (!run || _wake != null) return;
    final ms = m.msToNextFrame;
    _wake = Timer(Duration(microseconds: (ms * 1000).ceil()), () {
      _wake = null;
      if (!mounted || !identical(_motion, m)) return;
      // A hair past the boundary, so float rounding never misses it.
      if (m.advance(ms + 0.001)) setState(() {});
      _syncTicker();
    });
  }

  void _onTick(Duration elapsed) {
    // Frame times, not the ticker's own clock: they run on through a
    // glide pause.
    final stamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final last = _lastStamp;
    _lastStamp = stamp;
    final dt = last == null ? 0.0 : (stamp - last).inMicroseconds / 1000;
    final m = _motion;
    if (m == null || dt <= 0) return;
    final step = math.min(dt, (_resumeMs ?? 0) + _maxStepMs);
    _resumeMs = null;
    if (m.advance(step)) setState(() {});
    // The walk ended: switch to the timer.
    if (!m.walking) {
      _syncTicker();
      return;
    }
    _pauseGlide(m);
  }

  /// Drops a glide pause: the next start begins a fresh clock.
  void _cancelGlide() {
    _glide?.cancel();
    _glide = null;
    _resumeMs = null;
    _lastStamp = null;
  }

  /// Walking: nothing new to draw until the next sprite change or until
  /// the glide reaches the next physical pixel (every few vsyncs on a fast
  /// display), so no frames until just before then.
  void _pauseGlide(MoriMotion m) {
    final speed = widget.roam ? m.glideSpeed * _pxPerArt : 0.0;
    final due = math.min(
      m.msToNextFrame,
      msToNextPixel(m.smoothX * _pxPerArt, speed),
    );
    if (due <= _glideEarlyMs * 2) return;
    _ticker.stop();
    _glide = Timer(
      Duration(microseconds: ((due - _glideEarlyMs) * 1000).floor()),
      () {
        _glide = null;
        if (!mounted || !identical(_motion, m)) return;
        // The first tick covers the pause (the last frame time is kept).
        _resumeMs = due;
        if (!_ticker.isActive) _ticker.start();
      },
    );
  }

  /// Right button down on Mori: a pat at once (a pat still running starts
  /// over), and more while it stays down.
  void _petDown(PointerDownEvent e) {
    _petButtons = e.buttons;
    if (widget.petLine == null || e.buttons & kSecondaryMouseButton == 0) {
      return;
    }
    if (_suspended || !TickerMode.valuesOf(context).enabled) return;
    _petHeld = true;
    _pat();
  }

  /// The buttons last seen on Mori.
  int _petButtons = 0;

  /// With another button down, pressing or letting go of the right one
  /// comes as a move with new buttons, not as a down or an up.
  void _petMove(PointerMoveEvent e) {
    final was = _petButtons & kSecondaryMouseButton != 0;
    final now = e.buttons & kSecondaryMouseButton != 0;
    _petButtons = e.buttons;
    if (was && !now) {
      _petUp();
    } else if (!was && now && widget.petLine != null) {
      if (_suspended || !TickerMode.valuesOf(context).enabled) return;
      _petHeld = true;
      _pat();
    }
  }

  /// Released (or lost: cancelled, left, window hidden or inactive): the
  /// running pat finishes, no more follow.
  void _petUp() => _petHeld = false;

  void _pat() {
    _asksAtPat = _asks;
    _petOver?.cancel();
    _pet?.cancel();
    final sound = widget.petSound;
    if (sound != null) unawaited(sound.play(_petSound));
    _petSound = (_petSound + 1) % MoriPet.sounds;
    setState(() => _petFrame = 0);
    _syncTicker();
    _pet = Timer.periodic(MoriPet.frameTime, (t) {
      if (!mounted) return t.cancel();
      final next = _petFrame! + 1;
      if (next < MoriPet.frames) {
        setState(() => _petFrame = next);
        return;
      }
      t.cancel();
      _pet = null;
      if (_petHeld) return _pat();
      setState(() => _petFrame = null);
      _syncTicker();
      _petOver = Timer(MoriPet.settle - MoriPet.pat, _petEnded);
    });
  }

  /// No pat for a while: the next one starts the melody over, and Mori
  /// says it liked that.
  void _petEnded() {
    _petOver = null;
    _petSound = 0;
    final line = widget.petLine;
    if (line == null || !mounted || _suspended || _asks != _asksAtPat) {
      return;
    }
    _reactionDelay?.cancel();
    _userOpened = true;
    _userAt = DateTime.now();
    _open(line(), null, const Duration(seconds: 3), asked: true);
  }

  /// Stops petting (and its sound) at once, without the line.
  void _cancelPet() {
    _petHeld = false;
    _petOver?.cancel();
    _petOver = null;
    _petSound = 0;
    final petting = _pet != null;
    _pet?.cancel();
    _pet = null;
    if (petting) widget.petSound?.stop();
    if (_petFrame != null) {
      _petFrame = null;
      if (mounted) setState(() {});
      if (mounted) _syncTicker();
    }
  }

  static const _hiddenStates = {
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The window lost focus (still visible) or was hidden: a held button
    // is let go.
    if (state != AppLifecycleState.resumed) _petUp();
    if (!mounted) return;
    if (_hiddenStates.contains(state)) {
      if (_suspended) return;
      // Hidden: everything stops now, nothing replays on return.
      _suspended = true;
      _cancelPet();
      _closeBubble(now: true);
      _syncTicker();
    } else if (_suspended) {
      _suspended = false;
      _syncTicker();
    }
  }

  /// The summary, on click, Enter or Space. Already open: the text is
  /// refreshed and the 4 s restart. From the third quick tap a playful
  /// line goes under it.
  void _showBubble({bool tapped = false}) {
    _asks++;
    _reactionDelay?.cancel();
    _userOpened = true;
    final now = DateTime.now();
    _userAt = now;
    String? extra;
    if (tapped) {
      _taps
        ..removeWhere((t) => now.difference(t) > MoriChatter.pokeWindow)
        ..add(now);
      extra = widget.pokeLine?.call(_taps.length);
    }
    _open(null, null, const Duration(seconds: 4), extra: extra, asked: true);
  }

  void _onSay(MoriSay say) {
    if (_suspended || !TickerMode.valuesOf(context).enabled) return;
    if (say.userAsked) {
      _asks++;
      _reactionDelay?.cancel();
      _userOpened = true;
      _userAt = DateTime.now();
      _open(say.text, null, const Duration(seconds: 4), asked: true);
      return;
    }
    // Idle talk never covers a bubble that is up, nor what the user just
    // asked for.
    final at = _userAt;
    if (_showing ||
        (at != null && DateTime.now().difference(at) < _idleAfterUser)) {
      return;
    }
    _open(say.text, null, const Duration(milliseconds: 3200));
  }

  /// A reaction 240 ms after the value arrived, shown for 1.6 s; the
  /// user's own summary always wins.
  void _scheduleReaction(MoriReaction r) {
    _reactionDelay?.cancel();
    if (_suspended || !TickerMode.valuesOf(context).enabled) return;
    _reactionDelay = Timer(Motion.change, () {
      if (!mounted || (_userOpened && _showing)) return;
      _open(r.text, r.icon, const Duration(milliseconds: 1600));
    });
  }

  /// The bubble's main text as shown: widget mode splits a one-line
  /// summary in two; text with its own lines (reset times) stays.
  String _mainText() {
    final t = _shownText ?? widget.summary;
    return !widget.roam && !t.contains('\n') ? t.replaceFirst(' · ', '\n') : t;
  }

  int _letters() =>
      letterEnds(_mainText()).length +
      (_extra == null ? 0 : letterEnds(_extra!).length);

  /// Opens the bubble on [text] (null: the summary) and types it; it
  /// closes [hold] after the last letter. What the user [asked] for while
  /// a line is still typing shows whole at once; the same text asked for
  /// again is not typed again (only a new [extra] line is).
  void _open(
    String? text,
    IconData? icon,
    Duration hold, {
    String? extra,
    bool asked = false,
  }) {
    if (_suspended) return;
    _bubbleTimer?.cancel();
    final up = _showing && _bubbleAnim.status != AnimationStatus.reverse;
    final typing = _typing != null;
    final same = up && !typing && text == _shownText && icon == _shownIcon;
    setState(() {
      _shownText = text;
      _shownIcon = icon;
      _extra = extra;
    });
    _hold = hold;
    final letters = _letters();
    _startTyping(
      _reduced || (up && asked && typing)
          ? letters
          : same
          ? letterEnds(_mainText()).length
          : 0,
      letters,
    );
    if (!_showing) {
      _hovered = false;
      _showOverlay();
      if (_reduced) {
        _bubbleAnim.value = 1;
      } else {
        _bubbleAnim.forward(from: 0);
      }
    } else if (_bubbleAnim.status == AnimationStatus.reverse) {
      _bubbleAnim.forward();
    }
    // Its room may be scrolled off the top while Mori is not.
    if (widget.bubbleRoom && asked) {
      unawaited(
        Scrollable.ensureVisible(
          context,
          duration: Motion.of(context, Motion.base),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ),
      );
    }
  }

  void _startTyping(int from, int letters) {
    _typing?.cancel();
    _typing = null;
    _typedFrom = from;
    _typeSteps = from >= letters ? 1 : MoriTyping.steps(letters - from);
    _typedSteps.value = 1;
    if (_typedSteps.value >= _typeSteps) {
      _typed();
      return;
    }
    _typing = Timer.periodic(MoriTyping.step, (t) {
      if (!mounted) return t.cancel();
      _typedSteps.value++;
      if (_typedSteps.value >= _typeSteps) {
        t.cancel();
        _typing = null;
        _typed();
      }
    });
  }

  /// The last letter is out: the bubble's time starts (not while the
  /// pointer is on it; leaving it starts a shorter one).
  void _typed() {
    _bubbleTimer?.cancel();
    if (!_hovered) _bubbleTimer = Timer(_hold, () => _closeBubble());
  }

  /// The rest of the line at once.
  void _finishTyping() {
    final t = _typing;
    if (t == null) return;
    t.cancel();
    _typing = null;
    _typedSteps.value = _typeSteps;
    _typed();
  }

  /// TickerMode as of the last dependency change.
  bool _tickerOff = false;

  void _stopBubbleTimers() {
    _bubbleTimer?.cancel();
    _typing?.cancel();
    _typing = null;
    _reactionDelay?.cancel();
    _userOpened = false;
  }

  void _closeBubble({bool now = false}) {
    _stopBubbleTimers();
    if (!_showing) return;
    if (now || _reduced) {
      _bubbleAnim.value = 0;
      _hideOverlay();
      return;
    }
    _bubbleAnim.reverse().whenComplete(() {
      if (mounted && _bubbleAnim.isDismissed) _hideOverlay();
    });
  }

  /// The overlay goes: a pointer that was on it gets no exit event, so it
  /// no longer counts as hovering.
  void _hideOverlay() {
    _hovered = false;
    if (!widget.bubbleRoom) return _bubble.hide();
    setState(() => _inRoom = false);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.space) {
      _showBubble();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape && _showing) {
      _closeBubble();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _bubbleTimer?.cancel();
    _reactionDelay?.cancel();
    _typing?.cancel();
    _typedSteps.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _petOver?.cancel();
    if (_pet != null) widget.petSound?.stop();
    _pet?.cancel();
    _bubbleAnim.dispose();
    _focus.dispose();
    _wake?.cancel();
    _cancelGlide();
    _ticker.dispose();
    super.dispose();
  }

  /// What the user asked for takes the mouse: the wheel scrolls a long
  /// answer in the small widget, and it stays open while hovered. Other
  /// bubbles let every click through.
  Widget _ignoring({required Widget child}) =>
      IgnorePointer(ignoring: !_userOpened, child: child);

  /// Fading in and out, closing on a tap.
  Widget _bubbleBody({Offset? target, Offset? Function()? targetNow}) =>
      AnimatedBuilder(
        key: const ValueKey('mori-bubble'),
        animation: _bubbleAnim,
        builder: (context, child) {
          final t = _bubbleAnim.status == AnimationStatus.reverse
              ? Motion.exit.transform(_bubbleAnim.value)
              : Motion.enter.transform(_bubbleAnim.value);
          final dy = _bubbleAnim.status == AnimationStatus.reverse
              ? 2 * (1 - t)
              : 4 * (1 - t);
          return Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.translate(offset: Offset(0, dy), child: child),
          );
        },
        child: MouseRegion(
          onEnter: (_) {
            _hovered = true;
            _bubbleTimer?.cancel();
          },
          onExit: (_) {
            _hovered = false;
            if (!_showing || _typing != null) return;
            _bubbleTimer?.cancel();
            _bubbleTimer = Timer(_afterHover, () => _closeBubble());
          },
          child: TapRegion(
            groupId: this,
            child: GestureDetector(
              // Still typing: the rest at once; else it closes.
              onTap: () => _typing != null ? _finishTyping() : _closeBubble(),
              child: RepaintBoundary(
                child: ValueListenableBuilder<int>(
                  valueListenable: _typedSteps,
                  builder: (context, done, _) {
                    final main = _mainText();
                    return _Bubble(
                      target: target,
                      targetNow: targetNow,
                      beside: !widget.roam,
                      text: main,
                      label: _shownText ?? widget.summary,
                      extra: _extra,
                      icon: _shownIcon,
                      compact: !widget.roam,
                      letters: MoriTyping.shown(
                        _typedFrom,
                        _letters(),
                        done,
                        _typeSteps,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

  /// Mori's head now (global coordinates).
  Offset? _headNow() {
    final box = _spriteKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset(box.size.width / 2, box.size.height * 0.3));
  }

  /// See [Mori.bubbleRoom]. An unseen bubble holding all of the text (or
  /// none) makes the room, so it changes once, not with each typed line.
  /// [head]: 0 at the left edge, 1 at the right.
  Widget _room(double head) {
    final room = Visibility.maintain(
      visible: false,
      child: ExcludeSemantics(
        child: _Bubble(
          target: null,
          beside: false,
          text: _inRoom ? _mainText() : ' ',
          label: '',
          extra: _inRoom ? _extra : null,
          icon: _inRoom ? _shownIcon : null,
          letters: _inRoom ? _letters() : 1,
        ),
      ),
    );
    Widget limited(Widget child) => Align(
      // Whatever its width, some of the bubble is right above the head.
      alignment: Alignment(head * 2 - 1, 1),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _BubbleLayout.maxWidth),
        child: child,
      ),
    );
    final slot = Stack(
      children: [
        Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _BubbleLayout.maxWidth),
            child: room,
          ),
        ),
        if (_inRoom)
          Positioned.fill(
            child: limited(_ignoring(child: _bubbleBody(targetNow: _headNow))),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _reduced
          ? slot
          : AnimatedSize(
              duration: Motion.base,
              curve: Motion.enter,
              alignment: Alignment.bottomCenter,
              child: slot,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.height;
    final m = _motion;
    if (m == null) return SizedBox.square(dimension: h);

    // Whole physical pixels per art pixel, so the nearest-neighbour
    // scaling stays crisp; one art pixel is [unit] logical px.
    final n = m.manifest.frameSize;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final unit = math.max(1, (h * dpr / n).round()) / dpr;
    final size = n * unit;
    _pxPerArt = unit * dpr;
    final pet = _petFrame;
    final file = _reduced || pet != null
        ? m.restFrame(widget.stage).file
        : m.frame.file;

    Widget sprite = Image(
      image: MoriSprites.image(file, n),
      width: size,
      height: size,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.none,
      isAntiAlias: false,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
    );
    if (pet != null) {
      // Squashed in time with the hand, feet on the ground; the hand is
      // drawn over the head at the sprite's pixel scale.
      sprite = Stack(
        clipBehavior: Clip.none,
        children: [
          Transform(
            alignment: Alignment.bottomCenter,
            // Reduced motion: the hand pats, Mori does not squash.
            transform: _reduced
                ? Matrix4.identity()
                : Matrix4.diagonal3Values(
                    MoriPet.squashX(pet),
                    MoriPet.squashY[pet],
                    1,
                  ),
            child: sprite,
          ),
          Image(
            key: ValueKey('mori-pet-hand-$pet'),
            image: ResizeImage(
              AssetImage(MoriPet.hand(pet)),
              width: n,
              height: n,
            ),
            width: size,
            height: size,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.none,
            isAntiAlias: false,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
          ),
        ],
      );
    }
    if (widget.opacity < 1) {
      sprite = Opacity(opacity: widget.opacity, child: sprite);
    }
    // The sprites (and the hand) face right.
    if (m.facing < 0) sprite = Transform.flip(flipX: true, child: sprite);
    sprite = OverlayPortal.overlayChildLayoutBuilder(
      controller: _bubble,
      overlayChildBuilder: (context, info) {
        final anchor = MatrixUtils.transformRect(
          info.childPaintTransform,
          Offset.zero & info.childSize,
        );
        // The tail points at Mori's head (global coordinates).
        final overlay = Overlay.of(context).context.findRenderObject();
        final origin = overlay is RenderBox && overlay.hasSize
            ? overlay.localToGlobal(Offset.zero)
            : Offset.zero;
        final head =
            origin + Offset(anchor.center.dx, anchor.top + anchor.height * 0.3);
        return Positioned.fill(
          child: _ignoring(
            child: CustomSingleChildLayout(
              delegate: _BubbleLayout(anchor, beside: !widget.roam),
              child: _bubbleBody(target: head),
            ),
          ),
        );
      },
      child: TapRegion(
        groupId: this,
        onTapOutside: (_) {
          if (_showing) _closeBubble();
        },
        child: Focus(
          focusNode: _focus,
          onKeyEvent: _onKey,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              // So Esc can close what the click opened.
              _focus.requestFocus();
              _showBubble(tapped: true);
            },
            child: widget.petLine == null
                ? sprite
                : MouseRegion(
                    onExit: (_) => _petUp(),
                    child: Listener(
                      onPointerDown: _petDown,
                      onPointerMove: _petMove,
                      onPointerUp: (_) {
                        _petButtons = 0;
                        _petUp();
                      },
                      onPointerCancel: (_) {
                        _petButtons = 0;
                        _petUp();
                      },
                      child: sprite,
                    ),
                  ),
          ),
        ),
      ),
    );

    if (!widget.roam) {
      return SizedBox.square(
        dimension: h,
        child: OverflowBox(
          minWidth: size,
          maxWidth: size,
          minHeight: size,
          maxHeight: size,
          alignment: Alignment.bottomCenter,
          child: sprite,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        final maxX = (c.maxWidth / unit).floor() - n;
        m.setMaxX(maxX);
        // Reduced motion never reaches a loop point, so place a sleeping
        // Mori in its corner here.
        final x = _reduced && widget.stage == MoriStage.asleep
            ? math.max(0, maxX)
            : m.smoothX;
        final left = (x * unit * dpr).round() / dpr;
        final walk = Stack(
          clipBehavior: Clip.none,
          children: [
            // Snapped to whole physical pixels so the sprite stays crisp.
            Positioned(
              left: left,
              bottom: 0,
              child: KeyedSubtree(key: _spriteKey, child: sprite),
            ),
          ],
        );
        if (!widget.bubbleRoom) return walk;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _room(((left + size / 2) / c.maxWidth).clamp(0.0, 1.0)),
            SizedBox(height: h, child: walk),
          ],
        );
      },
    );
  }
}

/// Puts the speech bubble above Mori, or below or beside it when there is
/// no room, always inside the window.
class _BubbleLayout extends SingleChildLayoutDelegate {
  _BubbleLayout(this.anchor, {this.beside = false});

  /// Mori's sprite in overlay coordinates.
  final Rect anchor;

  /// Widget mode: over the info area right of Mori, centred vertically.
  final bool beside;

  double get margin => beside ? 8 : 12;
  double get gap => beside ? 8 : 8;
  static const maxBesideHeight = 88.0;

  /// Below this much room above and below, the bubble goes beside Mori.
  static const minVertical = 48.0;
  static const maxWidth = 320.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) {
    if (beside) {
      final left = anchor.right + gap;
      final w = c.maxWidth - margin - left;
      // Too narrow beside Mori (large text): use the whole width.
      return BoxConstraints(
        maxWidth: math.max(0, w >= 160 ? w : c.maxWidth - 2 * margin),
        maxHeight: math.max(
          0,
          math.min(maxBesideHeight, c.maxHeight - 2 * margin),
        ),
      );
    }
    var w = math.min(maxWidth, c.maxWidth - 2 * margin);
    final vertical = math.max(
      anchor.top - gap - margin,
      c.maxHeight - margin - anchor.bottom - gap,
    );
    if (vertical < minVertical) {
      final side = math.max(
        c.maxWidth - margin - anchor.right - gap,
        anchor.left - gap - margin,
      );
      if (side >= 120) w = math.min(w, side);
    }
    return BoxConstraints(
      maxWidth: math.max(0, w),
      maxHeight: math.max(0, c.maxHeight - 2 * margin),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    double clampX(double v) =>
        v.clamp(margin, math.max(margin, size.width - margin - child.width));
    double clampY(double v) =>
        v.clamp(margin, math.max(margin, size.height - margin - child.height));

    if (beside) {
      final x = anchor.right + gap + child.width <= size.width - margin
          ? anchor.right + gap
          : clampX(size.width - margin - child.width);
      return Offset(x, clampY(size.height / 2 - child.height / 2));
    }

    final above = anchor.top - gap - child.height;
    if (above >= margin) {
      return Offset(clampX(anchor.center.dx - child.width / 2), above);
    }
    final below = anchor.bottom + gap;
    if (below + child.height <= size.height - margin) {
      return Offset(clampX(anchor.center.dx - child.width / 2), below);
    }
    // Beside Mori, on whichever side has room.
    final y = clampY(anchor.center.dy - child.height / 2);
    final right = anchor.right + gap;
    if (right + child.width <= size.width - margin) return Offset(right, y);
    final left = anchor.left - gap - child.width;
    if (left >= margin) return Offset(left, y);
    return Offset(clampX(right), y);
  }

  @override
  bool shouldRelayout(_BubbleLayout old) =>
      old.anchor != anchor || old.beside != beside;
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.target,
    this.targetNow,
    required this.beside,
    required this.text,
    required this.label,
    required this.letters,
    this.extra,
    this.icon,
    this.compact = false,
  });

  /// Mori's head, where the tail points (global coordinates).
  final Offset? target;
  final Offset? Function()? targetNow;

  /// Placed beside Mori (the widget), not above or below it.
  final bool beside;

  /// The main text as shown; [label] is what screen readers get, whole
  /// from the start.
  final String text;
  final String label;

  /// Letters typed so far, of [text] and then [extra].
  final int letters;

  /// A smaller second line (a playful reply to repeated taps).
  final String? extra;
  final IconData? icon;

  /// Widget mode: 12/16 type, two lines ("… 사용" / "35분 뒤 리셋").
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final style = TextStyle(
      fontSize: compact ? 12 : 13,
      height: compact ? 16 / 12 : 18 / 13,
      fontWeight: FontWeight.w600,
      color: palette.text,
    );
    final mainLetters = letterEnds(text).length;
    Widget body = TypedText(
      text,
      letters: math.min(letters, mainLetters),
      style: style,
    );
    final more = extra;
    if (more != null && letters > mainLetters) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          body,
          TypedText(
            more,
            letters: letters - mainLetters,
            style: style.copyWith(
              fontSize: compact ? 11 : 12,
              color: palette.mutedText,
            ),
          ),
        ],
      );
    }
    if (icon != null) {
      body = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: TokColors.accent),
          const SizedBox(width: 6),
          Flexible(child: body),
        ],
      );
    }
    return Semantics(
      liveRegion: true,
      label: more == null ? label : '$label. $more',
      excludeSemantics: true,
      child: TailedBubble(
        target: target,
        targetNow: targetNow,
        axis: beside ? Axis.horizontal : Axis.vertical,
        color: palette.card,
        borderColor: TokColors.accent.withValues(alpha: 0.6),
        shadowColor: palette.shadow,
        child: Padding(
          padding: compact
              ? const EdgeInsets.all(8)
              : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: compact ? SingleChildScrollView(child: body) : body,
        ),
      ),
    );
  }
}
