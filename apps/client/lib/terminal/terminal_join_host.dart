// The starter's side of joining a directly connected terminal
// (`terminal_join_v1`, protocol/TERMINAL-COLLABORATION.md "Protocol v3"):
// which open terminals can be asked for, the people who ask, the room, and
// who types.
//
// Nothing of a terminal leaves the device before its person pressed Allow, and
// then only to a device [trustedVaultDevice] confirms.
import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../ssh/cloud_ssh.dart';
import 'terminal_collaboration_crypto.dart';
import 'terminal_collaboration_websocket.dart';
import 'terminal_join_api.dart';
import 'terminal_join_socket.dart';
import 'terminal_join_trust.dart';

/// Who this device is in one Vault, read when it is needed.
class TerminalJoinContext {
  const TerminalJoinContext({
    required this.api,
    required this.crypto,
    required this.identity,
    required this.accountId,
    required this.username,
    required this.vaultId,
    required this.membershipVersion,
  });

  final ApiClient api;
  final VaultCrypto crypto;
  final DeviceIdentity identity;
  final String accountId;
  final String username;
  final String vaultId;
  final int membershipVersion;

  Future<TrustedDevice> trust(String userId, String deviceId) =>
      trustedVaultDevice(
        api: api,
        crypto: crypto,
        identity: identity,
        vaultId: vaultId,
        membershipVersion: membershipVersion,
        userId: userId,
        deviceId: deviceId,
      );
}

typedef TerminalJoinChannelFactory = WebSocketChannel Function(Uri uri);

WebSocketChannel openTerminalJoinChannel(ApiClient api, Uri uri) =>
    createTerminalCollaborationWebSocketChannel(
      uri,
      insecure: api.insecureServer,
      origin: api.notificationsOrigin,
    );

/// One open, directly connected terminal of this window that may be offered.
abstract class TerminalJoinSource {
  /// Changes with every new connection of the terminal.
  String get key;
  String get vaultId;
  String get hostId;
  DateTime get startedAt;
  int get columns;
  int get rows;

  /// The visible screen, as output that repaints it.
  String screen();

  /// Output written after this call, until the returned function is called.
  void Function() listen(void Function(String text) onOutput);

  /// Input of the guest who has the keyboard.
  Future<void> input(Uint8List bytes);

  /// That guest's size; null when the keyboard is back.
  void follow((int, int)? size);

  /// Who is there; null while the terminal is not shared.
  void show(CloudSshRoster? roster);
}

class TerminalJoinScope {
  const TerminalJoinScope({
    required this.key,
    this.active = true,
    this.sources = const [],
  });

  static const none = TerminalJoinScope(key: null, active: false);

  /// Server, account and device; a change forgets everything.
  final String? key;

  /// False while locked: rooms close and offers are withdrawn.
  final bool active;
  final List<TerminalJoinSource> sources;
}

enum TerminalJoinProblem { untrusted, busy, failed }

/// The plaintext of an input frame that sizes the terminal instead of typing:
/// the guest with the keyboard sends it, never a terminal's own reply.
final _sizeInput = RegExp(r'^\x1b\[8;(\d{1,3});(\d{1,3})t$');

String terminalJoinSizeInput(int columns, int rows) =>
    '\x1b[8;$rows;${columns}t';

class _Ask {
  _Ask({
    required this.id,
    required this.userId,
    required this.deviceId,
    required this.username,
    required this.expiry,
  });

  final String id;
  final String userId;
  final String deviceId;
  final String username;
  Timer? expiry;
}

class _Guest {
  _Guest(this.device, this.context, this.secret);

  final TrustedDevice device;
  final TerminalCollaborationContext context;
  final Uint8List secret;
  final Map<String, int> sequence = {};
  bool needsScreen = true;

  /// A new keybox replaced this one, or the room closed.
  bool gone = false;

  void clear() {
    gone = true;
    secret.fillRange(0, secret.length, 0);
  }
}

class _Lease {
  _Lease(this.context, this.secret, this.signingKey);

  final TerminalControlContext context;
  final Uint8List secret;
  final Uint8List signingKey;
  int sequence = 0;
  bool revoking = false;

  void clear() => secret.fillRange(0, secret.length, 0);
}

class _Frame {
  _Frame(this.guest, this.kind, this.bytes);

  final _Guest guest;
  final String kind;
  final Uint8List bytes;
}

class _Room {
  _Room(this.join, this.sessionId, this.expiresAt);

  final TerminalJoinContext join;
  final String sessionId;
  final DateTime expiresAt;
  late final TerminalJoinSocket socket;
  final Map<String, _Guest> guests = {};

  /// Guests the server reports as present, by account.
  List<CloudSshParticipant> present = const [];
  String controller = '';
  String lastRoster = '';
  void Function()? unlisten;
  final output = StringBuffer();
  Timer? flush;
  Timer? empty;
  (int, int) size = (0, 0);
  final queue = <_Frame>[];
  int queuedBytes = 0;
  Future<void>? sending;
  int windowFrames = 0;
  int windowBytes = 0;
  DateTime window = clock.now();
  int epoch = 0;
  _Lease? lease;
  bool closed = false;

  bool presentUser(String userId) =>
      present.any((person) => person.userId == userId);
}

/// One offered terminal; also what its participants control acts on.
class _Offer implements SharedWindowActions {
  _Offer(this.host, this.source, this.sessionId);

  final TerminalJoinHost host;
  TerminalJoinSource source;
  String sessionId;
  final Map<String, _Ask> joins = {};
  final Map<String, _Ask> controls = {};

  /// Answered already; a PUT answer may still list them.
  final Set<String> answered = {};
  _Room? room;
  Future<void> turn = Future<void>.value();
  bool removed = false;
  bool shown = false;

  Future<void> inTurn(Future<void> Function() work) =>
      turn = turn.then((_) => work()).catchError((Object _) {});

  @override
  void decide(String requestId, {required bool allow}) =>
      host._decide(this, requestId, allow);

  @override
  void takeControl() => unawaited(host._revoke(this));

  @override
  bool canRemove(String userId) {
    final present = room?.present ?? const [];
    // The server has no way to put out one of several guests.
    return present.length == 1 && present.single.userId == userId;
  }

  @override
  void removeGuest(String userId) {
    if (canRemove(userId)) host._closeRoom(this);
  }

  @override
  void requestControl() {}

  @override
  void releaseControl() {}
}

class _Report {
  String sent = '';
  bool held = false;
  bool inFlight = false;
  bool again = false;
  bool gone = false;
  DateTime? lastPut;
  DateTime? retryAt;
  Timer? timer;
}

class TerminalJoinHost {
  TerminalJoinHost({
    required this.scope,
    required this.context,
    required this.api,
    required this.onProblem,
    this.channelFactory,
    String? clientId,
    String Function()? newId,
  }) : _newId = newId ?? const Uuid().v4,
       clientId = clientId ?? const Uuid().v4();

  static const renewal = Duration(seconds: 30);
  static const emptyRoomGrace = Duration(seconds: 30);

  /// Twelve hours, less room for a clock that differs from the server's.
  static const roomLifetime = Duration(hours: 11, minutes: 50);
  static const _batch = Duration(milliseconds: 50);
  static const _paceWindow = Duration(milliseconds: 100);
  static const _paceFrames = 20;
  static const _paceBytes = 320 * 1024;
  static const _maxQueuedBytes = 2 * 1024 * 1024;
  static const _chunk = 16 * 1024;

  final TerminalJoinScope Function() scope;

  /// Null while this device cannot seal a key for [vaultId].
  final TerminalJoinContext? Function(String vaultId) context;

  /// Also usable while locked, to take offers back.
  final ApiClient? Function() api;
  final void Function(TerminalJoinProblem problem) onProblem;
  final TerminalJoinChannelFactory? channelFactory;

  /// This window: each replaces only its own offers.
  final String clientId;
  final String Function() _newId;

  final Map<String, _Offer> _offers = {};
  final Map<String, _Report> _reports = {};
  String? _key;
  bool _disabled = false;
  bool _disposed = false;

  /// The participants control of the terminal [key] stands for.
  SharedWindowActions? actionsFor(String key) => _offers[key];

  /// Follows the app: called after every change.
  void sync() {
    if (_disposed) return;
    final next = scope();
    if (next.key != _key) {
      _forget();
      _key = next.key;
    }
    final sources = {
      if (next.active)
        for (final source in next.sources) source.key: source,
    };
    for (final key in _offers.keys.toList()) {
      if (sources.containsKey(key)) continue;
      final offer = _offers.remove(key)!;
      offer.removed = true;
      _closeRoom(offer, rotate: false);
      _clearAsks(offer);
      offer.source.show(null);
    }
    for (final source in sources.values) {
      final offer = _offers[source.key];
      if (offer == null) {
        _offers[source.key] = _Offer(this, source, _newId());
      } else {
        offer.source = source;
      }
    }
    for (final vaultId in {
      ..._reports.keys,
      for (final offer in _offers.values) offer.source.vaultId,
    }) {
      _evaluate(vaultId);
    }
  }

  /// The server said that somebody asked, or took a request back.
  void wake() {
    if (_disposed) return;
    for (final entry in _reports.entries.toList()) {
      entry.value.again = true;
      _evaluate(entry.key);
    }
  }

  /// The person typed in the terminal [key] stands for.
  void typed(String key) {
    final offer = _offers[key];
    final lease = offer?.room?.lease;
    if (lease != null && !lease.revoking) unawaited(_revoke(offer!));
  }

  /// The terminal [key] stands for has a new size.
  void resized(String key) {
    final room = _offers[key]?.room;
    if (room != null) _schedule(_offers[key]!, room);
  }

  List<_Offer> _desired(String vaultId) => [
    for (final offer in _offers.values)
      if (offer.source.vaultId == vaultId) offer,
  ].take(64).toList();

  void _evaluate(String vaultId) {
    final desired = _desired(vaultId);
    var report = _reports[vaultId];
    if (report == null) {
      if (desired.isEmpty) return;
      report = _reports[vaultId] = _Report();
    }
    report.timer?.cancel();
    report.timer = null;
    if (_disposed || _disabled || report.gone || report.inFlight) return;
    if (desired.isEmpty && !report.held) return;
    final signature = ([
      for (final o in desired) o.sessionId,
    ]..sort()).join(',');
    final now = clock.now();
    final last = report.lastPut;
    var at = now;
    if (!report.again && signature == report.sent && last != null) {
      at = last.add(renewal);
    }
    final retry = report.retryAt;
    if (retry != null && retry.isAfter(at)) at = retry;
    if (at.isAfter(now)) {
      report.timer = Timer(at.difference(now), () => _evaluate(vaultId));
      return;
    }
    unawaited(_put(vaultId, report, desired, signature));
  }

  Future<void> _put(
    String vaultId,
    _Report report,
    List<_Offer> desired,
    String signature,
  ) async {
    final client = api();
    if (client == null) return;
    final key = _key;
    report
      ..inFlight = true
      ..again = false
      ..lastPut = clock.now();
    if (desired.isNotEmpty) report.held = true;
    bool current() => !_disposed && _key == key && _reports[vaultId] == report;
    try {
      final body = await TerminalJoinApi(client, vaultId).putOffers(clientId, [
        for (final offer in desired)
          {
            'session_id': offer.sessionId,
            'host_id': offer.source.hostId,
            'started_at': offer.source.startedAt.toUtc().toIso8601String(),
            'columns': offer.source.columns.clamp(1, 500),
            'rows': offer.source.rows.clamp(1, 300),
          },
      ]);
      if (!current()) return;
      report
        ..sent = signature
        ..retryAt = null
        ..held = desired.isNotEmpty;
      _requests(desired, body['requests']);
    } catch (error) {
      if (current()) _putFailed(vaultId, report, error);
    } finally {
      report.inFlight = false;
      if (current()) _evaluate(vaultId);
    }
  }

  void _putFailed(String vaultId, _Report report, Object error) {
    final failure = error is ApiException ? error : null;
    final status = failure?.statusCode;
    if (status == 404 || failure?.code == 'VAULT_READ_ONLY') {
      report
        ..gone = true
        ..held = false;
    } else if (status == 503) {
      _disabled = true;
      report.held = false;
    } else {
      if (failure?.code == 'TERMINAL_SESSION_EXISTS') {
        for (final offer in _desired(vaultId)) {
          if (offer.room == null) offer.sessionId = _newId();
        }
      }
      report.retryAt = clock.now().add(renewal);
    }
  }

  /// The join requests the server holds for [offers].
  void _requests(List<_Offer> offers, Object? raw) {
    final waiting = raw is List ? raw.whereType<Map>().toList() : const <Map>[];
    for (final offer in offers) {
      if (offer.removed) continue;
      final mine = {
        for (final item in waiting)
          if (item['session_id'] == offer.sessionId &&
              item['request_id'] is String &&
              item['user_id'] is String &&
              item['device_id'] is String &&
              !offer.answered.contains(item['request_id']))
            item['request_id'] as String: item,
      };
      for (final id in offer.joins.keys.toList()) {
        if (!mine.containsKey(id)) offer.joins.remove(id)!.expiry?.cancel();
      }
      for (final entry in mine.entries) {
        final item = entry.value;
        offer.joins.putIfAbsent(
          entry.key,
          () => _Ask(
            id: entry.key,
            userId: item['user_id'] as String,
            deviceId: item['device_id'] as String,
            username: item['username'] is String
                ? item['username'] as String
                : '',
            expiry: _expiry(item['expires_at'], () {
              offer.joins.remove(entry.key);
              _publish(offer);
            }),
          ),
        );
      }
      _publish(offer);
    }
  }

  Timer _expiry(Object? expiresAt, void Function() then) {
    final at = DateTime.tryParse('$expiresAt');
    var left = at?.difference(clock.now()) ?? const Duration(seconds: 60);
    // The server's clock may differ: a request never lives longer than this.
    if (left <= Duration.zero || left > const Duration(seconds: 60)) {
      left = const Duration(seconds: 60);
    }
    return Timer(left, then);
  }

  void _clearAsks(_Offer offer) {
    for (final ask in [...offer.joins.values, ...offer.controls.values]) {
      ask.expiry?.cancel();
    }
    offer.joins.clear();
    offer.controls.clear();
  }

  void _publish(_Offer offer) {
    if (offer.removed) return;
    final room = offer.room;
    final self = context(offer.source.vaultId);
    if (self == null ||
        (offer.joins.isEmpty &&
            offer.controls.isEmpty &&
            (room == null || room.present.isEmpty))) {
      if (offer.shown) {
        offer.shown = false;
        offer.source.show(null);
      }
      return;
    }
    offer.shown = true;
    offer.source.show(
      CloudSshRoster(
        controller: room == null || room.controller.isEmpty
            ? self.accountId
            : room.controller,
        you: self.accountId,
        participants: [
          CloudSshParticipant(
            userId: self.accountId,
            username: self.username,
            starter: true,
            canControl: true,
          ),
          ...?room?.present,
        ],
        requests: [
          for (final ask in offer.joins.values)
            CloudSshRequest(
              id: ask.id,
              username: ask.username,
              wantsControl: false,
            ),
          for (final ask in offer.controls.values)
            CloudSshRequest(
              id: ask.id,
              username: ask.username,
              wantsControl: true,
            ),
        ],
      ),
    );
  }

  void _decide(_Offer offer, String requestId, bool allow) {
    final join = offer.joins.remove(requestId);
    final control = join == null ? offer.controls.remove(requestId) : null;
    final ask = join ?? control;
    if (ask == null) return;
    ask.expiry?.cancel();
    offer.answered.add(requestId);
    _publish(offer);
    if (join != null) {
      if (allow) {
        unawaited(offer.inTurn(() => _admit(offer, join)));
      } else {
        unawaited(_deny(offer, requestId));
      }
    } else if (allow) {
      unawaited(offer.inTurn(() => _grant(offer, ask)));
    } else {
      final room = offer.room;
      if (room != null) {
        unawaited(
          TerminalJoinApi(
            room.join.api,
            room.join.vaultId,
          ).denyControl(room.sessionId, requestId).catchError((Object _) {}),
        );
      }
    }
  }

  Future<void> _deny(_Offer offer, String requestId) async {
    final client = api();
    if (client == null) return;
    try {
      await TerminalJoinApi(
        client,
        offer.source.vaultId,
      ).denyJoin(offer.sessionId, requestId);
    } catch (_) {
      // The request runs out by itself.
    }
  }

  /// Lets the person who asked in: their device's key is checked, a new secret
  /// sealed to it, and the room made or widened.
  Future<void> _admit(_Offer offer, _Ask ask) async {
    final join = context(offer.source.vaultId);
    if (offer.removed || join == null) return;
    final sessionId = offer.sessionId;
    bool current() => !offer.removed && offer.sessionId == sessionId;
    final TrustedDevice device;
    try {
      device = await join.trust(ask.userId, ask.deviceId);
    } on TerminalJoinUntrusted {
      onProblem(TerminalJoinProblem.untrusted);
      await _deny(offer, ask.id);
      return;
    } catch (_) {
      onProblem(TerminalJoinProblem.failed);
      return;
    }
    if (!current()) return;
    var room = offer.room;
    if (room != null && room.join.membershipVersion != join.membershipVersion) {
      _closeRoom(offer);
      return;
    }
    final creating = room == null;
    if (creating) {
      final at = clock.now().toUtc().add(roomLifetime);
      room = _Room(
        join,
        sessionId,
        DateTime.utc(at.year, at.month, at.day, at.hour, at.minute, at.second),
      );
    }
    final guestKey = '${device.userId}/${device.deviceId}';
    // A new keybox replaces the old one: nothing sealed with it may follow.
    room.guests.remove(guestKey)?.clear();
    await room.sending;
    final crypto = TerminalCollaborationCrypto(join.crypto.sodium);
    final guest = _Guest(
      device,
      TerminalCollaborationContext(
        sessionId: sessionId,
        vaultId: join.vaultId,
        membershipVersion: join.membershipVersion,
        hostUserId: join.accountId,
        hostDeviceId: join.identity.deviceId,
        observerUserId: device.userId,
        observerDeviceId: device.deviceId,
      ),
      crypto.createSessionSecret(),
    );
    try {
      final body = <String, Object?>{
        'user_id': device.userId,
        'device_id': device.deviceId,
        'keybox': crypto.createKeybox(
          sessionSecret: guest.secret,
          hostIdentity: join.identity,
          observerEncryptionPublicKey: device.encryptionKey,
          context: guest.context,
          expiresAt: room.expiresAt,
        ),
        'join_request_id': ask.id,
      };
      if (creating) {
        await _create(offer, room, body);
      } else {
        final rooms = TerminalJoinApi(join.api, join.vaultId);
        try {
          await rooms.addObserver(sessionId, body);
        } on ApiException {
          rethrow;
        } catch (_) {
          // The answer was lost: the same body succeeds again.
          await rooms.addObserver(sessionId, body);
        }
      }
      if (!current() || room.closed || !identical(offer.room, room)) {
        guest.clear();
        return;
      }
      room.guests[guestKey] = guest;
      _watchEmpty(offer, room);
      _schedule(offer, room);
    } catch (error) {
      guest.clear();
      final code = error is ApiException ? error.code : null;
      // Withdrawn or expired meanwhile: nothing to say.
      if (code == 'TERMINAL_JOIN_REQUEST_UNAVAILABLE') return;
      if (current()) {
        if (code == 'TERMINAL_SESSION_EXISTS' ||
            (!creating && error is ApiException && error.statusCode == 404)) {
          _closeRoom(offer);
        }
        onProblem(
          error is ApiException &&
                  (error.statusCode == 429 ||
                      error.statusCode == 503 ||
                      code == 'TERMINAL_OBSERVER_LIMIT')
              ? TerminalJoinProblem.busy
              : TerminalJoinProblem.failed,
        );
      }
    }
  }

  Future<void> _create(
    _Offer offer,
    _Room room,
    Map<String, Object?> observer,
  ) async {
    final join = room.join;
    final response = await join.api.createTerminalCollaborationSession(
      join.vaultId,
      {
        'protocol_version': 3,
        'session_id': room.sessionId,
        'expires_at': room.expiresAt.toIso8601String(),
        'observers': [observer],
      },
    );
    try {
      final uri = join.api.terminalCollaborationWebSocketUri(
        response['connect_path'] as String,
      );
      final channel =
          channelFactory?.call(uri) ?? openTerminalJoinChannel(join.api, uri);
      room.socket = TerminalJoinSocket(
        channel: channel,
        sessionId: room.sessionId,
        role: 'host',
        bufferedAmount: () =>
            terminalCollaborationWebSocketBufferedAmount(channel),
        uplinkWaitTimeout: const Duration(seconds: 3),
        onMessage: (message) => _onMessage(offer, room, message),
        onDone: () {
          if (identical(offer.room, room)) _closeRoom(offer);
        },
      );
      if (offer.removed) throw StateError('The terminal closed.');
      offer.room = room;
      await room.socket.authenticate(response['host_ticket'] as String);
    } catch (_) {
      if (identical(offer.room, room)) offer.room = null;
      room.closed = true;
      unawaited(_delete(room));
      rethrow;
    }
    room.size = (offer.source.columns, offer.source.rows);
    room.unlisten = offer.source.listen((text) {
      if (room.closed) return;
      // Nobody to send to: the screen is painted for whoever comes.
      if (room.present.isEmpty) return;
      room.output.write(text);
      _schedule(offer, room);
    });
  }

  Future<void> _onMessage(
    _Offer offer,
    _Room room,
    Map<String, dynamic> message,
  ) async {
    if (room.closed) return;
    switch (message['type']) {
      case 'roster':
        _roster(offer, room, message);
      case 'control_request':
        final id = message['request_id'], user = message['user_id'];
        final device = message['device_id'];
        if (id is! String || user is! String || device is! String) return;
        offer.controls[id]?.expiry?.cancel();
        offer.controls[id] = _Ask(
          id: id,
          userId: user,
          deviceId: device,
          username: message['username'] is String
              ? message['username'] as String
              : '',
          expiry: _expiry(message['expires_at'], () {
            offer.controls.remove(id);
            _publish(offer);
          }),
        );
        _publish(offer);
      case 'control_request_ended':
        offer.controls.remove(message['request_id'])?.expiry?.cancel();
        _publish(offer);
      case 'controller_lease_ended':
        if (room.lease?.context.leaseId == message['lease_id']) {
          _endLease(offer, room);
        }
      case 'input':
        await _input(offer, room, message['frame']);
    }
  }

  void _roster(_Offer offer, _Room room, Map<String, dynamic> message) {
    final participants = message['participants'];
    if (participants is! List) return;
    final present = <CloudSshParticipant>[];
    var controller = '';
    for (final item in participants.whereType<Map>()) {
      final user = item['user_id'];
      if (user is! String) continue;
      if (item['controller'] == true) controller = user;
      if (item['role'] != 'guest') continue;
      present.add(
        CloudSshParticipant(
          userId: user,
          username: item['username'] is String
              ? item['username'] as String
              : '',
          starter: false,
          canControl: item['can_write'] == true,
        ),
      );
    }
    final text = jsonEncode(participants);
    // The server repeats the roster only for a new socket, so then somebody
    // connected again (or from a second device) and missed the screen.
    final again = text == room.lastRoster;
    final before = {for (final person in room.present) person.userId};
    for (final guest in room.guests.values) {
      final user = guest.device.userId;
      if (again || !before.contains(user)) guest.needsScreen = true;
    }
    room
      ..lastRoster = text
      ..present = present
      ..controller = controller;
    if (present.isEmpty) room.output.clear();
    _watchEmpty(offer, room);
    _publish(offer);
    _schedule(offer, room);
  }

  /// A room nobody is in closes after a moment, so a guest whose link dropped
  /// can come back without asking again.
  void _watchEmpty(_Offer offer, _Room room) {
    if (room.present.isNotEmpty) {
      room.empty?.cancel();
      room.empty = null;
      return;
    }
    room.empty ??= Timer(emptyRoomGrace, () {
      room.empty = null;
      if (!identical(offer.room, room) || room.present.isNotEmpty) return;
      if (offer.joins.isNotEmpty) return _watchEmpty(offer, room);
      _closeRoom(offer);
    });
  }

  void _schedule(_Offer offer, _Room room) {
    if (room.closed) return;
    room.flush ??= Timer(_batch, () {
      room.flush = null;
      _flush(offer, room);
    });
  }

  /// Queues what changed. Everything is taken in one synchronous step, so a
  /// new guest's screen holds exactly the output the others get before it.
  void _flush(_Offer offer, _Room room) {
    if (room.closed || offer.removed) return;
    final output = room.output.toString();
    room.output.clear();
    final size = (
      offer.source.columns.clamp(1, 500),
      offer.source.rows.clamp(1, 300),
    );
    final resized = size != room.size;
    room.size = size;
    final present = [
      for (final guest in room.guests.values)
        if (room.presentUser(guest.device.userId)) guest,
    ];
    if (present.isEmpty) return;
    Uint8List resize() => TerminalCollaborationCrypto.resizePlaintext(
      cols: size.$1,
      rows: size.$2,
    );
    for (final guest in present) {
      if (!guest.needsScreen && resized) {
        _queue(room, _Frame(guest, 'resize', resize()));
      }
    }
    final chunks = output.isEmpty ? const <Uint8List>[] : _split(output);
    for (final chunk in chunks) {
      for (final guest in present) {
        if (!guest.needsScreen) _queue(room, _Frame(guest, 'output', chunk));
      }
    }
    if (present.any((guest) => guest.needsScreen)) {
      final screen = _split(offer.source.screen());
      for (final guest in present) {
        if (!guest.needsScreen) continue;
        guest.needsScreen = false;
        _queue(room, _Frame(guest, 'resize', resize()));
        for (final chunk in screen) {
          _queue(room, _Frame(guest, 'output', chunk));
        }
      }
    }
    // Far behind: drop what waits and paint the screen again instead.
    if (room.queuedBytes > _maxQueuedBytes) {
      room.queue.clear();
      room.queuedBytes = 0;
      for (final guest in present) {
        guest.needsScreen = true;
      }
      _schedule(offer, room);
    }
    _pump(offer, room);
  }

  void _pump(_Offer offer, _Room room) {
    if (room.sending != null || room.queue.isEmpty || room.closed) return;
    room.sending = _send(offer, room).whenComplete(() {
      room.sending = null;
      // Frames queued between the loop's end and here.
      _pump(offer, room);
    });
  }

  static void _queue(_Room room, _Frame frame) {
    room.queue.add(frame);
    room.queuedBytes += frame.bytes.length;
  }

  static List<Uint8List> _split(String text) {
    final bytes = utf8.encode(text);
    final chunks = <Uint8List>[];
    for (var start = 0; start < bytes.length;) {
      var end = start + _chunk;
      if (end >= bytes.length) {
        end = bytes.length;
      } else {
        // Never inside a character.
        while (bytes[end] & 0xc0 == 0x80) {
          end--;
        }
      }
      chunks.add(Uint8List.sublistView(bytes, start, end));
      start = end;
    }
    return chunks;
  }

  /// Sends the queue in order, under the server's frame and byte rates: going
  /// over them ends the room.
  Future<void> _send(_Offer offer, _Room room) async {
    final crypto = TerminalCollaborationCrypto(room.join.crypto.sodium);
    try {
      while (room.queue.isNotEmpty && !room.closed) {
        final frame = room.queue.removeAt(0);
        room.queuedBytes -= frame.bytes.length;
        final guest = frame.guest;
        if (guest.gone) continue;
        final size = (frame.bytes.length + 16) * 4 ~/ 3 + 4;
        if (clock.now().difference(room.window) >= _paceWindow) {
          room
            ..window = clock.now()
            ..windowFrames = 0
            ..windowBytes = 0;
        }
        if (room.windowFrames >= _paceFrames ||
            room.windowBytes + size > _paceBytes) {
          await Future<void>.delayed(
            _paceWindow - clock.now().difference(room.window),
          );
          room
            ..window = clock.now()
            ..windowFrames = 0
            ..windowBytes = 0;
          if (guest.gone || room.closed) continue;
        }
        room
          ..windowFrames += 1
          ..windowBytes += size;
        final sequence = (guest.sequence[frame.kind] ?? 0) + 1;
        final sealed = await crypto.encryptFrame(
          sessionSecret: guest.secret,
          hostIdentity: room.join.identity,
          context: guest.context,
          sequence: sequence,
          kind: frame.kind,
          plaintext: frame.bytes,
        );
        if (guest.gone || room.closed) continue;
        guest.sequence[frame.kind] = sequence;
        await room.socket.send(jsonEncode({'type': 'frame', 'frame': sealed}));
      }
    } catch (_) {
      // Nothing may follow an uncertain frame.
      if (identical(offer.room, room)) _closeRoom(offer);
    }
  }

  Future<void> _grant(_Offer offer, _Ask ask) async {
    final room = offer.room;
    final guest = room?.guests['${ask.userId}/${ask.deviceId}'];
    if (room == null || room.closed || guest == null) return;
    if (room.lease != null && !await _revoke(offer)) return;
    if (room.closed || guest.gone) return;
    final join = room.join;
    final crypto = TerminalCollaborationCrypto(join.crypto.sodium);
    final leaseId = _newId();
    final context = TerminalControlContext(
      sessionId: room.sessionId,
      vaultId: join.vaultId,
      membershipVersion: join.membershipVersion,
      hostUserId: join.accountId,
      hostDeviceId: join.identity.deviceId,
      controllerUserId: ask.userId,
      controllerDeviceId: ask.deviceId,
      leaseId: leaseId,
      controlEpoch: room.epoch + 1,
    );
    final lease = _Lease(
      context,
      crypto.createControlSecret(),
      guest.device.signingKey,
    );
    final body = <String, Object?>{
      'controller_user_id': ask.userId,
      'controller_device_id': ask.deviceId,
      'lease_id': leaseId,
      'control_epoch': context.controlEpoch,
      'expires_at': room.expiresAt.toIso8601String(),
      'keybox': crypto.createControlKeybox(
        controlSecret: lease.secret,
        hostIdentity: join.identity,
        controllerEncryptionPublicKey: guest.device.encryptionKey,
        context: context,
        expiresAt: room.expiresAt,
      ),
    };
    // Input may arrive before the answer to the grant does.
    room.lease = lease;
    Future<void> post() => join.api.createTerminalControllerLease(
      vaultId: join.vaultId,
      sessionId: room.sessionId,
      body: body,
    );
    try {
      try {
        await post();
      } on ApiException {
        rethrow;
      } catch (_) {
        await post();
      }
      room.epoch = context.controlEpoch;
    } on ApiException {
      if (identical(room.lease, lease)) _endLease(offer, room);
      onProblem(TerminalJoinProblem.failed);
    } catch (_) {
      // Whether the server granted it is unknown: start over.
      if (identical(offer.room, room)) _closeRoom(offer);
      onProblem(TerminalJoinProblem.failed);
    }
  }

  /// Takes the keyboard back. Input of the guest is dropped from this moment;
  /// a server that cannot be told loses the whole room instead.
  Future<bool> _revoke(_Offer offer) async {
    final room = offer.room;
    final lease = room?.lease;
    if (room == null || lease == null) return true;
    lease.revoking = true;
    try {
      await room.join.api.revokeTerminalControllerLease(
        vaultId: room.join.vaultId,
        sessionId: room.sessionId,
      );
    } catch (error) {
      if (error is! ApiException || error.statusCode != 404) {
        if (identical(offer.room, room)) _closeRoom(offer);
        return false;
      }
    }
    if (identical(room.lease, lease)) _endLease(offer, room);
    return true;
  }

  void _endLease(_Offer offer, _Room room) {
    final lease = room.lease;
    if (lease == null) return;
    lease.clear();
    room
      ..lease = null
      ..controller = room.join.accountId;
    offer.source.follow(null);
    _publish(offer);
  }

  Future<void> _input(_Offer offer, _Room room, Object? raw) async {
    final lease = room.lease;
    if (lease == null || lease.revoking || raw is! Map) return;
    final frame = Map<String, dynamic>.from(raw);
    if (frame['lease_id'] != lease.context.leaseId ||
        frame['sequence'] != lease.sequence + 1) {
      return;
    }
    final Uint8List bytes;
    try {
      bytes = await TerminalCollaborationCrypto(room.join.crypto.sodium)
          .decryptInputFrame(
            controlSecret: Uint8List.fromList(lease.secret),
            controllerSigningPublicKey: lease.signingKey,
            expectedContext: lease.context,
            frame: frame,
            expectedSequence: lease.sequence + 1,
          );
    } on Object {
      return;
    }
    if (!identical(room.lease, lease) || lease.revoking || room.closed) {
      bytes.fillRange(0, bytes.length, 0);
      return;
    }
    lease.sequence++;
    // Input proves the grant, also while its answer is still on the way.
    room.epoch = lease.context.controlEpoch;
    final size = bytes.length <= 16
        ? _sizeInput.firstMatch(String.fromCharCodes(bytes))
        : null;
    if (size != null) {
      offer.source.follow((
        int.parse(size[2]!).clamp(1, 500),
        int.parse(size[1]!).clamp(1, 300),
      ));
      return;
    }
    await offer.source.input(bytes);
  }

  /// Ends the room of [offer]; the terminal itself goes on. It is offered
  /// again under a new session id.
  void _closeRoom(_Offer offer, {bool rotate = true}) {
    final room = offer.room;
    offer.room = null;
    if (room == null) return;
    room.closed = true;
    room.unlisten?.call();
    room.flush?.cancel();
    room.empty?.cancel();
    room.queue.clear();
    room.output.clear();
    for (final guest in room.guests.values) {
      guest.clear();
    }
    room.guests.clear();
    if (room.lease != null) {
      room.lease!.clear();
      room.lease = null;
      offer.source.follow(null);
    }
    for (final ask in offer.controls.values) {
      ask.expiry?.cancel();
    }
    offer.controls.clear();
    unawaited(room.socket.close());
    unawaited(_delete(room));
    if (rotate && !offer.removed) {
      _clearAsks(offer);
      offer.sessionId = _newId();
      _publish(offer);
      _evaluate(offer.source.vaultId);
    }
  }

  Future<void> _delete(_Room room) async {
    try {
      await room.join.api
          .stopTerminalCollaborationSession(
            vaultId: room.join.vaultId,
            sessionId: room.sessionId,
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // The closed socket ends the room as well.
    }
  }

  /// Sign-out and app close: close the rooms and take the offers back while
  /// the session still can.
  Future<void> shutdown() async {
    for (final offer in _offers.values) {
      offer.removed = true;
      _closeRoom(offer, rotate: false);
      _clearAsks(offer);
      offer.source.show(null);
    }
    _offers.clear();
    final client = api();
    final clearing = <Future<void>>[];
    for (final entry in _reports.entries) {
      entry.value.timer?.cancel();
      if (!entry.value.held || client == null) continue;
      entry.value.held = false;
      entry.value.sent = '';
      clearing.add(
        Future.sync(
          () =>
              TerminalJoinApi(client, entry.key).putOffers(clientId, const []),
        ).then<void>((_) {}, onError: (Object _) {}),
      );
    }
    await Future.wait(clearing);
  }

  void _forget() {
    for (final offer in _offers.values) {
      offer.removed = true;
      _closeRoom(offer, rotate: false);
      _clearAsks(offer);
      offer.source.show(null);
    }
    _offers.clear();
    for (final report in _reports.values) {
      report.timer?.cancel();
    }
    _reports.clear();
    _disabled = false;
  }

  void dispose() {
    if (_disposed) return;
    unawaited(shutdown());
    _disposed = true;
    for (final report in _reports.values) {
      report.timer?.cancel();
    }
    _reports.clear();
  }
}
