import 'dart:math';

import 'package:tokmori_core/tokmori_core.dart';

import 'mori_manifest.dart';

/// Milliseconds until `px.round()` changes for a position [px] moving at
/// [speed] per ms (infinite when it holds still).
double msToNextPixel(double px, double speed) {
  if (speed == 0) return double.infinity;
  final r = px.roundToDouble();
  return ((speed > 0 ? r + 0.5 : r - 0.5) - px) / speed;
}

/// Mori's behaviour: which clip and frame to show, where Mori stands and
/// which way it faces. Pure Dart; driven by [advance] with elapsed time, so
/// tests use a fake clock and a seeded [Random].
///
/// Positions are in native art pixels (one sprite is 32 wide). The walk art
/// plants a foot and pushes it back [stepPx] per frame, so Mori moves
/// exactly [stepPx] at every walk frame change and never in between; moving
/// continuously would make the planted foot slide.
///
/// Rules:
/// - Awake and roaming: walk segments of [walkCycles] whole step cycles in
///   one direction (turning at the box edges), then stand on the idle loop
///   for [standMs]. Walk plays only while moving and Mori moves only on walk
///   frames.
/// - Standing, at the idle loop point (idle frame 0 again): look up when
///   asked ([requestLookUp]) or every [lookupGapMs]; else walk when the
///   stand time is over; else fidget every [fidgetGapMs]; else blink every
///   [blinkGapMs]. One-shots return to idle frame 0. A look up goes
///   lookup_in, lookup_hold for [lookupHoldMs] (whole hold cycles), then
///   lookup_out, facing the middle of the box where the panels are.
/// - A request while walking lets the step cycle finish, then looks up.
/// - Stage changes take effect at the next loop point (walk, idle, sleep
///   cycle end or a one-shot's end). Asleep: Mori stops in the right
///   corner (when roaming) and loops sleep, with sleep_twitch every
///   [twitchGapMs].
class MoriMotion {
  MoriMotion({
    required this.manifest,
    required MoriStage stage,
    this.roam = true,
    Random? random,
  }) : _rand = random ?? Random(),
       _set = stage,
       _pending = stage {
    _nextBlink = _pick(blinkGapMs);
    _nextFidget = _pick(fidgetGapMs);
    _nextLookup = _pick(lookupGapMs);
    if (stage == MoriStage.asleep) {
      _enterSleep(0);
    } else {
      _enterStanding(0);
    }
  }

  static const stepPx = 2;
  static const standMs = (2000, 6000);
  static const blinkGapMs = (3000, 6000);
  static const fidgetGapMs = (12000, 25000);
  static const lookupGapMs = (30000, 60000);
  static const lookupHoldMs = (1500, 3000);
  static const twitchGapMs = (20000, 40000);
  static const walkCycles = (2, 8);

  final MoriManifest manifest;
  final Random _rand;

  MoriStage _set;
  MoriStage _pending;

  /// Walks when true; otherwise stays put (widget mode).
  bool roam;
  String _clip = MoriClips.idle;
  int _i = 0;
  double _into = 0;
  double _t = 0;
  int _x = 0;
  int _dir = 1;
  int _maxX = 0;
  int _cyclesLeft = 0;
  bool _lookWanted = false;
  bool _looking = false;
  double _standUntil = 0;
  double _holdUntil = 0;
  late double _nextBlink;
  late double _nextFidget;
  late double _nextLookup;
  double _nextTwitch = 0;

  /// Clip set being shown (a requested stage applies at a loop point).
  MoriStage get stage => _set;
  String get clip => _clip;
  int get frameIndex => _i;
  MoriFrame get frame => manifest.clip(_set, _clip).frames[_i];
  int get x => _x;

  /// Position for drawing, in art pixels: [x] plus the part of the next
  /// step already covered in the current walk frame, so Mori glides at the
  /// stride's pace instead of jumping a whole step at each frame change.
  /// Equals [x] at every frame boundary, so the planted foot still lands
  /// where the art puts it.
  double get smoothX {
    if (!_gliding) return _x.toDouble();
    return _x + stepPx * facing * (_into / frame.ms).clamp(0.0, 1.0);
  }

  /// How fast [smoothX] moves until the next frame change, in art pixels
  /// per ms (0 while it holds still).
  double get glideSpeed => _gliding ? stepPx * facing / frame.ms : 0;

  bool get _gliding {
    if (_clip != MoriClips.walk) return false;
    final frames = manifest.clip(_set, _clip).frames;
    if (_i < frames.length - 1) return true;
    // The cycle's last frame only steps when another cycle follows.
    final frameEnd = _t - _into + frame.ms;
    return _cyclesLeft > 1 &&
        roam &&
        !_lookWanted &&
        _pending == _set &&
        frameEnd < _nextLookup;
  }

  /// 1 = facing right (as drawn), -1 = flipped.
  ///
  /// At a box edge the next step turns around, so Mori already faces (and
  /// glides) the new way during the frame that leads into that step.
  int get facing {
    if (_clip != MoriClips.walk) return _dir;
    final nx = _x + stepPx * _dir;
    return nx < 0 || nx > _maxX ? -_dir : _dir;
  }

  bool get walking => _clip == MoriClips.walk;

  /// Time until the shown frame changes. Nothing else moves in between
  /// unless [walking] (the glide), so a standing or sleeping Mori needs no
  /// drawing until then.
  double get msToNextFrame => frame.ms - _into;
  double get elapsedMs => _t;

  /// The still frame for reduced motion: idle 0, or sleep 0 when asleep.
  MoriFrame restFrame(MoriStage s) => manifest
      .clip(s, s == MoriStage.asleep ? MoriClips.sleep : MoriClips.idle)
      .frames
      .first;

  /// Rightmost x (box width minus the sprite, in art pixels).
  void setMaxX(int maxX) {
    _maxX = max(0, maxX);
    if (_set == MoriStage.asleep && roam) {
      _x = _maxX;
    } else {
      _x = _x.clamp(0, _maxX);
    }
  }

  void setStage(MoriStage s) => _pending = s;

  /// New usage data: look up at the panels soon. Ignored while asleep or
  /// already looking up.
  void requestLookUp() {
    if (_set == MoriStage.asleep || _pending == MoriStage.asleep) return;
    if (_looking) return;
    _lookWanted = true;
  }

  /// Moves time forward by [ms]. Returns whether the frame, position or
  /// facing changed.
  bool advance(double ms) {
    if (ms <= 0) return false;
    _t += ms;
    _into += ms;
    var changed = false;
    while (_into >= frame.ms) {
      _into -= frame.ms;
      _nextFrame(_t - _into);
      changed = true;
    }
    return changed || walking;
  }

  double _pick((num, num) range) =>
      range.$1 + _rand.nextDouble() * (range.$2 - range.$1);

  void _play(String clip) {
    _clip = clip;
    _i = 0;
  }

  void _nextFrame(double now) {
    final c = manifest.clip(_set, _clip);
    if (_i < c.frames.length - 1) {
      _i++;
      if (_clip == MoriClips.walk) _step();
      return;
    }
    _clipEnded(now);
  }

  void _clipEnded(double now) {
    final ended = _clip;
    switch (ended) {
      case MoriClips.lookupIn:
        _holdUntil = now + _pick(lookupHoldMs);
        _play(MoriClips.lookupHold);
        return;
      case MoriClips.lookupHold:
        _play(now >= _holdUntil ? MoriClips.lookupOut : MoriClips.lookupHold);
        return;
      case MoriClips.lookupOut:
        _looking = false;
        _lookWanted = false;
        _nextLookup = now + _pick(lookupGapMs);
    }

    // Loop point: a requested stage takes over here.
    if (_pending != _set) {
      final wasAsleep = _set == MoriStage.asleep;
      _set = _pending;
      if (_set == MoriStage.asleep) return _enterSleep(now);
      if (wasAsleep) return _enterStanding(now);
    }

    switch (ended) {
      case MoriClips.walk:
        _cyclesLeft--;
        final lookDue = _lookWanted || now >= _nextLookup;
        if (_cyclesLeft > 0 && roam && !lookDue) {
          _play(MoriClips.walk);
          _step();
          return;
        }
        _enterStanding(now);
        if (lookDue) _startLookup();
      case MoriClips.idle:
        _decide(now);
      case MoriClips.sleep:
        if (now >= _nextTwitch) {
          _nextTwitch = now + _pick(twitchGapMs);
          _play(MoriClips.sleepTwitch);
        } else {
          _play(MoriClips.sleep);
        }
      case MoriClips.sleepTwitch:
        _play(MoriClips.sleep);
      default: // blink, fidget, lookup_out
        _play(MoriClips.idle);
    }
  }

  /// At the idle loop point.
  void _decide(double now) {
    if (_lookWanted || now >= _nextLookup) {
      _startLookup();
    } else if (roam && now >= _standUntil && _maxX >= _cycleRoom) {
      _startWalk();
    } else if (now >= _nextFidget) {
      _nextFidget = now + _pick(fidgetGapMs);
      _play(MoriClips.fidget);
    } else if (now >= _nextBlink) {
      _nextBlink = now + _pick(blinkGapMs);
      _play(MoriClips.blink);
    } else {
      _play(MoriClips.idle);
    }
  }

  /// Art pixels one walk cycle covers.
  int get _cycleRoom =>
      stepPx * manifest.clip(_set, MoriClips.walk).frames.length;

  void _startWalk() {
    final room = _cycleRoom;
    var dir = _rand.nextBool() ? 1 : -1;
    final ahead = dir > 0 ? _maxX - _x : _x;
    if (ahead < room) dir = -dir;
    _dir = dir;
    _cyclesLeft =
        walkCycles.$1 + _rand.nextInt(walkCycles.$2 - walkCycles.$1 + 1);
    _play(MoriClips.walk);
  }

  void _step() {
    var nx = _x + stepPx * _dir;
    if (nx < 0 || nx > _maxX) {
      _dir = -_dir;
      nx = _x + stepPx * _dir;
    }
    _x = nx.clamp(0, _maxX);
  }

  void _startLookup() {
    _looking = true;
    _lookWanted = false;
    if (roam && _maxX > 0) _dir = _x * 2 < _maxX ? 1 : -1;
    _play(MoriClips.lookupIn);
  }

  void _enterStanding(double now) {
    _standUntil = now + _pick(standMs);
    _play(MoriClips.idle);
  }

  void _enterSleep(double now) {
    _looking = false;
    _lookWanted = false;
    _nextTwitch = now + _pick(twitchGapMs);
    if (roam) _x = _maxX;
    _play(MoriClips.sleep);
  }
}
