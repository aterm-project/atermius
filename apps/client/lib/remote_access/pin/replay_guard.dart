import '../contracts.dart';
import '../crypto/codec.dart';
import 'pin_store.dart';

/// `client_hello` replay guard and handshake rate limits (design §7.11,
/// protocol §10.1 steps 8-10), shared by every instance of the device
/// through guard.json under the `pin` lock:
///
/// - `(requester_device_id, nonce)` pairs and `link_id`s are kept 15 min,
///   at most 4096; when full, new handshakes are refused rather than live
///   entries evicted;
/// - at most 10 handshakes in flight, 30 per minute in total and 10 per
///   minute per requester device.
const _previewSuffix = '|preview';

final class RemoteReplayGuard {
  RemoteReplayGuard({
    required this._store,
    required this.instanceId,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const replayWindow = Duration(minutes: 15);
  static const maxEntries = 4096;
  static const maxInFlight = 10;
  static const maxPerMinute = 30;
  static const maxPerRequesterPerMinute = 10;

  /// Preview handshakes (design §7.8a) have a budget of their own, so
  /// opening the session chooser never uses up the requester's real
  /// handshakes; they still count as in flight and in the replay guard.
  static const maxPreviewsPerRequesterPerMinute = 20;
  static const rateWindow = Duration(minutes: 1);

  /// A handshake in flight is forgotten after this even if its instance
  /// died without releasing it (the target's handshake timeout is 120 s).
  static const inFlightTtl = Duration(seconds: 130);

  final RemotePinStore _store;
  final String instanceId;
  final DateTime Function() _clock;

  /// Admits one `client_hello`, in protocol order: replay (`HELLO_REPLAYED`),
  /// deny list ([denied] -> `PEER_DENIED`), then rate limits
  /// (`HANDSHAKE_RATE_LIMITED` with `retryAfter`). Returns null when the
  /// handshake may proceed; it then counts as in flight until [release].
  ///
  /// [continuingLink] is true for the second and third `client_hello` on the
  /// link that recorded [linkId] itself.
  Future<RemoteAccessException?> admit({
    required String requesterDeviceId,
    required String nonce,
    required String linkId,
    required bool continuingLink,
    required bool denied,
    bool preview = false,
  }) => _store.locked(() async {
    final now = _clock();
    final guard = _GuardState.parse(await _store.readGuard(), _store.deviceId)
      ..prune(now);
    if (guard.replay.any(
          (e) => e.device == requesterDeviceId && e.nonce == nonce,
        ) ||
        (!continuingLink && guard.links.any((e) => e.id == linkId))) {
      return const RemoteAccessException(RemoteErrorCode.helloReplayed);
    }
    if (guard.replay.length >= maxEntries || guard.links.length >= maxEntries) {
      final oldest = guard.replay.isEmpty
          ? now.add(replayWindow)
          : guard.replay
                .map((e) => e.expires)
                .reduce((a, b) => a.isBefore(b) ? a : b);
      return RemoteAccessException(
        RemoteErrorCode.handshakeRateLimited,
        retryAfter: _seconds(oldest.difference(now)),
      );
    }
    guard.replay.add(
      _ReplayEntry(requesterDeviceId, nonce, now.add(replayWindow)),
    );
    if (!continuingLink) {
      guard.links.add(_LinkEntry(linkId, now.add(replayWindow)));
    }
    if (denied) {
      await _store.writeGuard(guard.toJson(_store.deviceId));
      return const RemoteAccessException(RemoteErrorCode.peerDenied);
    }
    final rateKey = preview ? '$requesterDeviceId$_previewSuffix' : requesterDeviceId;
    final recent = guard.rate
        .where(
          (e) =>
              now.difference(e.time) < rateWindow &&
              e.device.endsWith(_previewSuffix) == preview,
        )
        .toList();
    final mine = recent.where((e) => e.device == rateKey).toList();
    final perRequester = preview
        ? maxPreviewsPerRequesterPerMinute
        : maxPerRequesterPerMinute;
    final inFlight = guard.inFlight
        .where((e) => !(e.instance == instanceId && e.link == linkId))
        .toList();
    RemoteAccessException? limited;
    if (inFlight.length >= maxInFlight) {
      final first = inFlight
          .map((e) => e.expires)
          .reduce((a, b) => a.isBefore(b) ? a : b);
      limited = RemoteAccessException(
        RemoteErrorCode.handshakeRateLimited,
        retryAfter: _seconds(first.difference(now)),
      );
    } else if (!preview && recent.length >= maxPerMinute) {
      limited = RemoteAccessException(
        RemoteErrorCode.handshakeRateLimited,
        retryAfter: _seconds(recent.first.time.add(rateWindow).difference(now)),
      );
    } else if (mine.length >= perRequester) {
      limited = RemoteAccessException(
        RemoteErrorCode.handshakeRateLimited,
        retryAfter: _seconds(mine.first.time.add(rateWindow).difference(now)),
      );
    }
    if (limited == null) {
      guard.rate.add(_RateEntry(rateKey, now));
      guard.inFlight
        ..removeWhere((e) => e.instance == instanceId && e.link == linkId)
        ..add(_InFlightEntry(instanceId, linkId, now.add(inFlightTtl)));
    }
    await _store.writeGuard(guard.toJson(_store.deviceId));
    return limited;
  });

  /// Ends the in-flight entry of [linkId] in this instance.
  Future<void> release(String linkId) => _store.locked(() async {
    final guard = _GuardState.parse(await _store.readGuard(), _store.deviceId);
    final before = guard.inFlight.length;
    guard.inFlight.removeWhere(
      (e) => e.instance == instanceId && e.link == linkId,
    );
    if (guard.inFlight.length != before) {
      guard.prune(_clock());
      await _store.writeGuard(guard.toJson(_store.deviceId));
    }
  });

  static Duration _seconds(Duration value) {
    final seconds = (value.inMilliseconds + 999) ~/ 1000;
    return Duration(seconds: seconds < 1 ? 1 : seconds);
  }
}

class _ReplayEntry {
  _ReplayEntry(this.device, this.nonce, this.expires);
  final String device;
  final String nonce;
  final DateTime expires;
}

class _LinkEntry {
  _LinkEntry(this.id, this.expires);
  final String id;
  final DateTime expires;
}

class _InFlightEntry {
  _InFlightEntry(this.instance, this.link, this.expires);
  final String instance;
  final String link;
  final DateTime expires;
}

class _RateEntry {
  _RateEntry(this.device, this.time);
  final String device;
  final DateTime time;
}

/// guard.json: `{v, device_id, replay[{d, n, exp}], links[{id, exp}],
/// inflight[{instance, link, exp}], rate[{d, t}]}`.
class _GuardState {
  final List<_ReplayEntry> replay = [];
  final List<_LinkEntry> links = [];
  final List<_InFlightEntry> inFlight = [];
  final List<_RateEntry> rate = [];

  static _GuardState parse(Map<String, Object?>? json, String deviceId) {
    final state = _GuardState();
    // Absent, foreign (restored from another device) or malformed: start
    // empty. Entries are short-lived, so nothing of value is lost.
    if (json == null || json['v'] != 1 || json['device_id'] != deviceId) {
      return state;
    }
    List<Map<String, Object?>> list(String key) {
      final value = json[key];
      if (value is! List) return const [];
      return [
        for (final item in value)
          if (item is Map) Map<String, Object?>.from(item),
      ];
    }

    for (final e in list('replay')) {
      final exp = RemoteCodec.tryTimestamp(e['exp']);
      if (e['d'] is String && e['n'] is String && exp != null) {
        state.replay.add(
          _ReplayEntry(e['d']! as String, e['n']! as String, exp),
        );
      }
    }
    for (final e in list('links')) {
      final exp = RemoteCodec.tryTimestamp(e['exp']);
      if (e['id'] is String && exp != null) {
        state.links.add(_LinkEntry(e['id']! as String, exp));
      }
    }
    for (final e in list('inflight')) {
      final exp = RemoteCodec.tryTimestamp(e['exp']);
      if (e['instance'] is String && e['link'] is String && exp != null) {
        state.inFlight.add(
          _InFlightEntry(e['instance']! as String, e['link']! as String, exp),
        );
      }
    }
    for (final e in list('rate')) {
      final t = RemoteCodec.tryTimestamp(e['t']);
      if (e['d'] is String && t != null) {
        state.rate.add(_RateEntry(e['d']! as String, t));
      }
    }
    state.rate.sort((a, b) => a.time.compareTo(b.time));
    return state;
  }

  void prune(DateTime now) {
    replay.removeWhere((e) => !e.expires.isAfter(now));
    links.removeWhere((e) => !e.expires.isAfter(now));
    inFlight.removeWhere((e) => !e.expires.isAfter(now));
    rate.removeWhere(
      (e) => now.difference(e.time) >= RemoteReplayGuard.rateWindow,
    );
  }

  Map<String, Object?> toJson(String deviceId) => {
    'v': 1,
    'device_id': deviceId,
    'replay': [
      for (final e in replay)
        {'d': e.device, 'n': e.nonce, 'exp': RemoteCodec.timestamp(e.expires)},
    ],
    'links': [
      for (final e in links)
        {'id': e.id, 'exp': RemoteCodec.timestamp(e.expires)},
    ],
    'inflight': [
      for (final e in inFlight)
        {
          'instance': e.instance,
          'link': e.link,
          'exp': RemoteCodec.timestamp(e.expires),
        },
    ],
    'rate': [
      for (final e in rate) {'d': e.device, 't': RemoteCodec.timestamp(e.time)},
    ],
  };
}
