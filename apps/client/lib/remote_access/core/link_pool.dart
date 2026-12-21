// Requester-side link pool (design §7.5, §8.1, §8.6): at most one link per
// target instance per process, reused for every channel, closed after 15 s
// without channels; POST /links with an idempotent request_id; the C1
// handshake with pane-scoped prompts; "stale advert -> refresh once, retry
// once"; the CTRL `grant` hand-off and `server_grant.request`.
import 'dart:async';

import 'package:uuid/uuid.dart';

import '../contracts.dart';
import 'control_socket.dart';
import 'link_connection.dart';
import 'remote_access_api.dart';
import 'remote_security_suite.dart';

class RemoteOutboundLink {
  RemoteOutboundLink._(this.key, this.connection, this.secured);

  final String key;
  final RemoteLinkConnection connection;
  final RemoteSecuredLink secured;
  bool _grantDelivered = false;
  Timer? _linger;
  Completer<Map<String, Object?>>? _serverGrant;
  Future<void> _serverGrantChain = Future.value();
  String? revokedCode;

  String get linkId => connection.linkId;
  String get peerDeviceId => connection.peerDeviceId;
  bool get isClosed => connection.isClosed;
}

class RemoteLinkPool {
  RemoteLinkPool({
    required this.api,
    required this.connector,
    required this.suite,
    required this.accountId,
    required this.selfDeviceId,
    required this.selfPlatform,
    required this.instanceId,
    required this.expectation,
    required this.refreshDirectory,
    this.linger = const Duration(seconds: 15),
    this.handshakeTimeout = const Duration(seconds: 150),
    this.onChanged,
  });

  final RemoteAccessApi Function() api;
  final RemoteSocketConnector connector;
  final RemoteSecuritySuite Function() suite;
  final String accountId;
  final String selfDeviceId;
  final String selfPlatform;
  final String instanceId;
  final RemotePeerExpectation Function(String deviceId) expectation;
  final Future<void> Function() refreshDirectory;
  final Duration linger;
  final Duration handshakeTimeout;
  final void Function()? onChanged;

  static const _uuid = Uuid();

  final Map<String, RemoteOutboundLink> _links = {};
  final Map<String, Future<RemoteOutboundLink>> _connecting = {};
  final Set<RemoteLinkConnection> _handshaking = {};
  bool _closed = false;
  String _closeCode = RemoteErrorCode.linkClosed;

  Iterable<RemoteOutboundLink> get links => _links.values;

  /// A preview link (design §7.8a) is a link of its own: its grant only
  /// watches, so it never carries an ordinary channel and the reverse.
  static String _key(RemoteTargetRef target, {bool preview = false}) =>
      '${target.deviceId}|${target.instanceId ?? ''}${preview ? '|preview' : ''}';

  Future<RemoteChannel> openChannel(
    RemoteTargetRef target,
    Map<String, Object?> open, {
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
    bool preview = false,
  }) async {
    final link = await _link(
      target,
      pinPrompt: preview ? null : pinPrompt,
      cancel: cancel,
      preview: preview,
    );
    link._linger?.cancel();
    link._linger = null;
    try {
      return await link.connection.mux.open(open, cancel: cancel);
    } finally {
      _scheduleLinger(link);
    }
  }

  Future<String> requestServerGrant(
    RemoteTargetRef target, {
    required String protocol,
    required String host,
    required int port,
    RemotePinPrompt? pinPrompt,
  }) async {
    final link = await _link(target, pinPrompt: pinPrompt);
    link._linger?.cancel();
    link._linger = null;
    final result = Completer<String>();
    link._serverGrantChain = link._serverGrantChain.then((_) async {
      final answer = Completer<Map<String, Object?>>();
      link._serverGrant = answer;
      try {
        link.connection.sendLinkControl({
          't': 'server_grant.request',
          'protocol': protocol,
          'host': host,
          'port': port,
        });
        final message = await Future.any([
          answer.future,
          link.connection.done.then<Map<String, Object?>>(
            (code) => throw RemoteAccessException(code),
          ),
        ]).timeout(const Duration(seconds: 20));
        final token = message['token'];
        if (message['t'] == 'server_grant' &&
            token is String &&
            isRemoteTicket(token)) {
          result.complete(token);
        } else {
          final code = message['code'];
          result.completeError(
            RemoteAccessException(
              code is String ? code : RemoteErrorCode.featureOff,
            ),
          );
        }
      } on TimeoutException {
        result.completeError(
          const RemoteAccessException(RemoteErrorCode.targetTimeout),
        );
      } on Object catch (error) {
        result.completeError(
          error is RemoteAccessException
              ? error
              : const RemoteAccessException(RemoteErrorCode.linkClosed),
        );
      } finally {
        link._serverGrant = null;
      }
    });
    try {
      return await result.future;
    } finally {
      _scheduleLinger(link);
    }
  }

  Future<RemoteOutboundLink> _link(
    RemoteTargetRef target, {
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
    bool preview = false,
  }) async {
    if (_closed) throw RemoteAccessException(_closeCode);
    final key = _key(target, preview: preview);
    final existing = _links[key];
    if (existing != null && !existing.isClosed) return existing;
    final pending = _connecting[key];
    if (pending != null) return pending;
    final future = _establish(key, target, pinPrompt, cancel, preview);
    _connecting[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_connecting[key], future)) _connecting.remove(key);
    }
  }

  Future<RemoteOutboundLink> _establish(
    String key,
    RemoteTargetRef target,
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
    bool preview,
  ) async {
    var retriedStaleAdvert = false;
    while (true) {
      try {
        return await _attempt(key, target, pinPrompt, cancel, preview);
      } on RemoteAccessException catch (error) {
        if (error.code == RemoteErrorCode.pinRequired &&
            !retriedStaleAdvert &&
            !preview) {
          // The downgrade rule failed against our cached advert: refresh the
          // directory once and retry once on a new link (design §7.5).
          retriedStaleAdvert = true;
          await refreshDirectory();
          continue;
        }
        rethrow;
      }
    }
  }

  Future<RemoteLinkTicket> _createLink(RemoteTargetRef target) async {
    final requestId = _uuid.v4();
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return await api().createLink(
          targetDeviceId: target.deviceId,
          targetInstanceId: target.instanceId,
          requesterInstanceId: instanceId,
          requestId: requestId,
        );
      } on RemoteAccessException {
        rethrow;
      } on Object catch (error) {
        // Transport failure: the same request_id makes the retry
        // idempotent (protocol §4.3).
        lastError = error;
      }
    }
    throw lastError is RemoteAccessException
        ? lastError
        : const RemoteAccessException(RemoteErrorCode.targetOffline);
  }

  Future<RemoteOutboundLink> _attempt(
    String key,
    RemoteTargetRef target,
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
    bool preview,
  ) async {
    final ticket = await _createLink(target);
    if (_closed) throw RemoteAccessException(_closeCode);
    final client = api();
    final connection = await RemoteLinkConnection.connect(
      connector: connector,
      uri: client.webSocketUri(RemoteAccessProtocol.linkPath),
      insecure: client.insecure,
      ticket: ticket.ticket,
      role: RemoteLinkRole.requester,
      linkId: ticket.linkId,
      expectedPeerDeviceId: target.deviceId,
      expectedTerminator: 'device',
    );
    _handshaking.add(connection);
    var cancelled = false;
    cancel?.then((_) {
      if (_handshaking.contains(connection)) {
        cancelled = true;
        connection.close(RemoteErrorCode.linkClosed);
      }
    }, onError: (Object _) {});
    RemoteSecuredLink secured;
    try {
      if (_closed) throw RemoteAccessException(_closeCode);
      secured = await suite().linkSecurity
          .requester(
            context: RemoteLinkContext(
              linkId: ticket.linkId,
              accountId: accountId,
              selfDeviceId: selfDeviceId,
              selfPlatform: selfPlatform,
              peerDeviceId: target.deviceId,
              peerInstanceId: connection.peerInstanceId,
              preview: preview,
            ),
            transport: connection,
            expectation: expectation(target.deviceId),
            pinPrompt: pinPrompt,
          )
          .timeout(handshakeTimeout);
    } on TimeoutException {
      connection.close(RemoteErrorCode.handshakeTimeout);
      throw const RemoteAccessException(RemoteErrorCode.handshakeTimeout);
    } on RemoteAccessException catch (error) {
      if (!connection.isClosed) connection.close(error.code);
      if (cancelled) {
        throw const RemoteAccessException(RemoteErrorCode.pinCancelled);
      }
      throw RemoteAccessException(
        error.code,
        retryAfter: error.retryAfter,
        attemptsLeft: error.attemptsLeft,
        deviceId: error.deviceId ?? target.deviceId,
      );
    } finally {
      _handshaking.remove(connection);
    }
    if (connection.isClosed || _closed) {
      if (!connection.isClosed) connection.close(_closeCode);
      throw RemoteAccessException(
        cancelled
            ? RemoteErrorCode.pinCancelled
            : connection.closeCode ?? _closeCode,
      );
    }
    final link = RemoteOutboundLink._(key, connection, secured);
    connection.linkControl.listen((message) => _onLinkControl(link, message));
    connection.mux.onCountChanged = (count) {
      if (count == 0) {
        _scheduleLinger(link);
      } else {
        link._linger?.cancel();
        link._linger = null;
      }
    };
    connection.secure(secured.cipher);
    _links[key] = link;
    onChanged?.call();
    unawaited(
      connection.done.then((code) {
        link._linger?.cancel();
        if (identical(_links[key], link)) _links.remove(key);
        if (!preview &&
            (code == RemoteErrorCode.grantRevoked ||
                code == RemoteErrorCode.peerDenied ||
                link.revokedCode != null)) {
          suite().linkSecurity.forgetResumption(target.deviceId);
        }
        onChanged?.call();
      }),
    );
    return link;
  }

  void _onLinkControl(RemoteOutboundLink link, Map<String, Object?> message) {
    switch (message['t']) {
      case 'grant':
        final grantId = message['grant_id'];
        final expires = message['expires_at'];
        final idle = message['idle_ttl'];
        final expiresAt = expires is String ? DateTime.tryParse(expires) : null;
        // Once per link, after a full handshake (contract §21.2): C1 binds
        // it to the resumption secret that handshake derived.
        final accept = link.secured.acceptGrant;
        if (accept != null &&
            !link._grantDelivered &&
            grantId is String &&
            grantId.length <= 64 &&
            expiresAt != null &&
            idle is int &&
            idle > 0) {
          link._grantDelivered = true;
          accept(Map<String, Object?>.of(message));
        }
      case 'server_grant':
      case 'server_grant.denied':
        final waiting = link._serverGrant;
        if (waiting != null && !waiting.isCompleted) waiting.complete(message);
      case 'revoked':
        final code = message['code'];
        link.revokedCode = code is String ? code : RemoteErrorCode.grantRevoked;
      default:
        // Unknown link-scope CTRL is ignored on device links (protocol §12).
        break;
    }
  }

  void _scheduleLinger(RemoteOutboundLink link) {
    if (link.isClosed || link.connection.mux.activeCount > 0) return;
    if (link._serverGrant != null) return;
    link._linger?.cancel();
    link._linger = Timer(linger, () {
      if (link.connection.mux.activeCount == 0 && link._serverGrant == null) {
        link.connection.close();
      }
    });
  }

  /// Closes every outbound link (lock, sign-out) with [code].
  void closeAll(String code) {
    for (final connection in _handshaking.toList()) {
      connection.close(code);
    }
    for (final link in _links.values.toList()) {
      link._linger?.cancel();
      link.connection.close(code);
    }
    _links.clear();
  }

  void dispose([String code = RemoteErrorCode.linkClosed]) {
    _closed = true;
    _closeCode = code;
    closeAll(code);
  }
}
