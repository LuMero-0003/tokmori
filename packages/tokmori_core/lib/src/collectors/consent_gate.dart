import 'dart:async';

/// A consent that can be withdrawn at any time. Each grant is a new
/// generation: work started under one grant ([take]) stays valid only
/// while that same grant lasts, so turning off and on again never lets
/// the older work go on.
class ConsentGate {
  bool _allowed = false;
  int _generation = 0;
  Completer<void> _withdrawn = Completer<void>();

  bool get allowed => _allowed;

  /// Grants or withdraws. A change starts a new generation; withdrawing
  /// also completes [ConsentTicket.withdrawn] of every ticket taken so far.
  void set(bool allowed) {
    if (allowed == _allowed) return;
    _allowed = allowed;
    _generation++;
    if (!allowed) {
      _withdrawn.complete();
      _withdrawn = Completer<void>();
    }
  }

  /// A ticket for the current grant, or null while there is none.
  ConsentTicket? take() =>
      _allowed ? ConsentTicket._(this, _generation, _withdrawn.future) : null;
}

/// Work done under one grant of a [ConsentGate].
class ConsentTicket {
  ConsentTicket._(this._gate, this._generation, this.withdrawn);

  final ConsentGate _gate;
  final int _generation;

  /// Completes when this grant is withdrawn (used to abort a request).
  final Future<void> withdrawn;

  /// Whether the grant this ticket was taken under still holds.
  bool get valid => _gate._allowed && _gate._generation == _generation;
}
