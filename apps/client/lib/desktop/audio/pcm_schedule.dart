/// Keeps sound close to the picture: playback starts with a short buffer
/// against jitter, and what has piled up beyond [maxAhead] seconds is thrown
/// away. After a silence it starts afresh.
class PcmSchedule {
  PcmSchedule({this.lead = 0.1, this.maxAhead = 0.35});

  final double lead, maxAhead;
  double _end = 0;

  /// Where a chunk of [duration] seconds starts, on the clock of [now].
  /// `flush`: drop everything still queued first. `silence`: seconds with
  /// nothing queued before the chunk.
  ({double start, bool flush, double silence}) add(
    double now,
    double duration,
  ) {
    final dry = _end <= now;
    final behind = !dry && _end - now > maxAhead;
    final start = dry || behind ? now + lead : _end;
    _end = start + duration;
    return (start: start, flush: behind, silence: dry || behind ? lead : 0);
  }

  void reset() => _end = 0;
}
