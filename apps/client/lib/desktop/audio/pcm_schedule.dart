import 'dart:math' as math;

/// Keeps sound whole first and close to the picture second.
///
/// Sound arrives in bursts: while the picture is painted or the line stalls,
/// nothing comes, and then everything at once. Playback starts [lead] seconds
/// behind; a stall longer than that plays out dry once, and the burst after it
/// leaves enough queued to bridge the next one. What was never needed during
/// [window] seconds is left out again, and more than [maxAhead] is never
/// queued. Leaving out always means the newest chunks: what is queued plays on
/// without a hole.
class PcmSchedule {
  PcmSchedule({this.lead = 0.1, this.maxAhead = 0.6, this.window = 10});

  final double lead, maxAhead, window;
  double _end = 0, _surplus = 0;

  /// The least that was queued when a chunk arrived, since [_since].
  double _least = double.infinity, _since = 0;

  /// Where a chunk of [duration] seconds starts, on the clock of [now].
  /// `skip`: leave this chunk out. `silence`: seconds with nothing queued
  /// before the chunk.
  ({double start, bool skip, double silence}) add(double now, double duration) {
    final ahead = _end - now;
    if (ahead <= 0) {
      _end = now + lead + duration;
      _surplus = 0;
      _least = double.infinity;
      _since = now;
      return (start: now + lead, skip: false, silence: lead);
    }
    _least = math.min(_least, ahead);
    if (now - _since >= window) {
      // Not worth a jump in the sound below half the lead.
      final spare = _least - lead;
      _surplus = spare > lead / 2 ? spare : 0;
      _least = double.infinity;
      _since = now;
    }
    if (_surplus >= duration || ahead + duration > maxAhead) {
      _surplus = math.max(0, _surplus - duration);
      return (start: _end, skip: true, silence: 0);
    }
    _surplus = 0;
    final start = _end;
    _end += duration;
    return (start: start, skip: false, silence: 0);
  }

  void reset() => _end = 0;
}
