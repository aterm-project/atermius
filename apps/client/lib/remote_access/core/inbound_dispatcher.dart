// Target-side link dispatcher (design §4.4, §10 "Dispatcher invariant",
// protocol §10.6, §12, §14): runs the handshake (C1) or `server_open`,
// enforces the server-terminated invariant before any handler runs, checks
// every OPEN against Remote Access, the grant, the tier, the feature, Session
// Sync and the caps, and binds each link to its grant.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import '../contracts.dart';
import 'channel_mux.dart';
import 'link_connection.dart';
import 'link_frames.dart';
import 'server_grant_book.dart';

/// The requester details shown in Active Remote Sessions.
typedef RemoteRequesterDescription = ({
  String name,
  String platform,
  String keyFingerprint,
});

/// What the dispatcher asks its owner (the controller) at decision time.
abstract interface class RemoteDispatchPolicy {
  /// Remote Access on, workspace unlocked, not suspended.
  bool get accepting;
  bool get sessionSync;

  /// Features this target advertises (protocol §7).
  Set<String> get features;

  /// Synchronous view of the persisted deny list.
  bool isDenied(String deviceId);

  /// Open channels of this device across all its instances.
  int get deviceChannelCount;
  RemoteRequesterDescription describe(String deviceId);
}

/// One inbound link on this target instance.
class RemoteInboundLink {
  RemoteInboundLink._(this.connection, this.requesterDeviceId);

  final RemoteLinkConnection connection;
  final String requesterDeviceId;
  String get linkId => connection.linkId;
  bool get serverTerminated => connection.terminator == 'server';

  RemoteSecuredLink? secured;
  String? grantId;
  RemoteRequesterTier tier = RemoteRequesterTier.limited;
  String requesterPlatform = 'unknown';
  RemoteServerGrantUse? serverGrant;
  DateTime? authenticatedAt;
  bool _egressOpened = false;
  final Map<int, RemoteInboundChannelView> channels = {};
  final Set<MuxChannel> _live = {};

  bool get authenticated => authenticatedAt != null;
  bool get pinVerified => secured?.pinVerified ?? false;

  RemoteInboundLinkView view({
    required String instanceId,
    required RemoteRequesterDescription requester,
  }) => RemoteInboundLinkView(
    linkId: linkId,
    instanceId: instanceId,
    requesterDeviceId: requesterDeviceId,
    requesterName: requester.name,
    requesterPlatform: requesterPlatform == 'unknown'
        ? requester.platform
        : requesterPlatform,
    keyFingerprint: requester.keyFingerprint,
    authenticatedAt: authenticatedAt ?? clock.now(),
    pinVerified: pinVerified,
    tier: tier,
    serverTerminated: serverTerminated,
    channels: channels.values.toList(growable: false),
    grantId: grantId ?? '',
  );
}

/// Channel kind -> advertised feature that must be present (protocol §7).
String? featureForOpen(String kind, Map<String, Object?> params) =>
    switch (kind) {
      RemoteChannelKind.egressTcp => RemoteFeature.egress,
      RemoteChannelKind.attachTerminal => RemoteFeature.attachTerminal,
      RemoteChannelKind.attachDesktop => RemoteFeature.attachDesktop,
      RemoteChannelKind.listSerialPorts => RemoteFeature.serial,
      RemoteChannelKind.spawnConsole =>
        params.containsKey('serial')
            ? RemoteFeature.serial
            : RemoteFeature.console,
      RemoteChannelKind.spawnSession => RemoteFeature.spawnSession,
      RemoteChannelKind.sessionEnd => null,
      _ => null,
    };

class RemoteInboundDispatcher {
  RemoteInboundDispatcher({
    required this.policy,
    required this.serverGrants,
    required this.accountId,
    required this.selfDeviceId,
    required this.selfPlatform,
    this.handshakeTimeout = const Duration(seconds: 120),
    this.maxDeviceChannels = 64,
    this.onChanged,
    this.onAuthenticated,
    this.onEvent,
    this.resolveHostLabel,
  });

  final RemoteDispatchPolicy policy;
  final RemoteServerGrantBook serverGrants;
  final String accountId;
  final String selfDeviceId;
  final String selfPlatform;
  final Duration handshakeTimeout;
  final int maxDeviceChannels;

  /// Any link or channel was added, authenticated or removed.
  final void Function()? onChanged;
  final void Function(RemoteInboundLink link)? onAuthenticated;
  final void Function(String event, String deviceId)? onEvent;

  /// The saved name of the Host a channel dials, looked up on this device
  /// (design §12); null shows `host:port`.
  final String? Function(String host, int? port, String? protocol)?
  resolveHostLabel;

  final Map<String, RemoteChannelHandler> _handlers = {};
  final Map<String, RemoteInboundLink> _links = {};

  /// Open links. A link leaves this list in the same turn it is closed
  /// (revoke, Remote Access off, lock), before its socket finishes.
  Iterable<RemoteInboundLink> get links =>
      _links.values.where((link) => !link.connection.isClosed);
  int get channelCount =>
      links.fold(0, (total, link) => total + link._live.length);
  Set<String> get registeredKinds => _handlers.keys.toSet();

  void registerHandler(RemoteChannelHandler handler) {
    if (handler.kind == RemoteChannelKind.attachFilesReserved) {
      // Reserved in v1 (I33); OPENs of it keep failing UNSUPPORTED_KIND.
      return;
    }
    _handlers[handler.kind] = handler;
  }

  /// Serves one paired target-side link until it ends.
  Future<void> serve(
    RemoteLinkConnection connection, {
    required RemoteLinkSecurity? security,
    required RemoteRequesterGate gate,
  }) async {
    final link = RemoteInboundLink._(connection, connection.peerDeviceId);
    _links[link.linkId] = link;
    onChanged?.call();
    unawaited(
      connection.done.then((_) {
        if (identical(_links[link.linkId], link)) _links.remove(link.linkId);
        onChanged?.call();
      }),
    );
    try {
      if (link.serverTerminated) {
        await _serveServerTerminated(link, security);
      } else {
        await _serveDevice(link, security, gate);
      }
    } on Object {
      if (!connection.isClosed) connection.fail(RemoteErrorCode.internal);
    }
  }

  Future<Uint8List?> _firstHello(RemoteLinkConnection connection) async {
    try {
      return await connection.receiveHello().timeout(handshakeTimeout);
    } on TimeoutException {
      connection.fail(RemoteErrorCode.handshakeTimeout);
    } on RemoteAccessException {
      // Closed while waiting.
    }
    return null;
  }

  static Map<String, Object?>? _json(Uint8List body) {
    try {
      return decodeJsonBody(body);
    } on Object {
      return null;
    }
  }

  void _sendReject(RemoteLinkConnection connection, String code) =>
      connection.sendHello(encodeJsonBody({'msg': 'reject', 'code': code}));

  Future<void> _serveDevice(
    RemoteInboundLink link,
    RemoteLinkSecurity? security,
    RemoteRequesterGate gate,
  ) async {
    final connection = link.connection;
    final started = clock.now();
    final first = await _firstHello(connection);
    if (first == null) return;
    final message = _json(first);
    if (message?['msg'] == 'server_open') {
      // `server_open` is never accepted on a device link (protocol §10.6).
      _sendReject(connection, RemoteErrorCode.protocolError);
      connection.fail(RemoteErrorCode.protocolError);
      onEvent?.call('server_open_refused', link.requesterDeviceId);
      return;
    }
    if (security == null || !policy.accepting) {
      _sendReject(connection, RemoteErrorCode.remoteAccessOff);
      connection.fail(RemoteErrorCode.remoteAccessOff);
      return;
    }
    if (policy.isDenied(link.requesterDeviceId)) {
      _sendReject(connection, RemoteErrorCode.peerDenied);
      connection.fail(RemoteErrorCode.peerDenied);
      return;
    }
    connection.unreadHello(first);
    final remaining = handshakeTimeout - clock.now().difference(started);
    RemoteSecuredLink secured;
    try {
      secured = await security
          .target(
            context: RemoteLinkContext(
              linkId: link.linkId,
              accountId: accountId,
              selfDeviceId: selfDeviceId,
              selfPlatform: selfPlatform,
              peerDeviceId: link.requesterDeviceId,
            ),
            transport: connection,
            gate: gate,
          )
          .timeout(remaining.isNegative ? Duration.zero : remaining);
    } on TimeoutException {
      connection.fail(RemoteErrorCode.handshakeTimeout);
      return;
    } on RemoteAccessException catch (error) {
      onEvent?.call('handshake_failed:${error.code}', link.requesterDeviceId);
      connection.fail(error.code);
      return;
    }
    final grantId = secured.grantId;
    if (grantId == null) {
      connection.fail(RemoteErrorCode.internal);
      return;
    }
    // target() counted this link against the grant's idle lifetime; it is
    // released when the link ends, whichever way (contract §21.2).
    unawaited(connection.done.then((_) => security.grants.linkClosed(grantId)));
    if (connection.isClosed) return;
    if (!policy.accepting) {
      connection.fail(RemoteErrorCode.remoteAccessOff);
      return;
    }
    if (policy.isDenied(link.requesterDeviceId)) {
      connection.fail(RemoteErrorCode.peerDenied);
      return;
    }
    link
      ..secured = secured
      ..grantId = grantId
      ..tier = secured.tier
      ..requesterPlatform = secured.peerPlatform
      ..authenticatedAt = clock.now();
    final mux = connection.mux;
    mux.onOpen = (id, payload) => _decideDeviceOpen(link, security, payload);
    mux.onAccepted = (channel, acceptance) =>
        _run(link, channel, acceptance, security);
    mux.ctrlFilter = (channel, message) => _filterCtrl(link, channel, message);
    connection.secure(secured.cipher);
    if (secured.auth != RemoteLinkAuth.resume &&
        secured.auth != RemoteLinkAuth.preview &&
        secured.peerPlatform != 'web') {
      final expires =
          secured.grantExpiresAt ?? clock.now().add(const Duration(hours: 8));
      connection.sendLinkControl({
        't': 'grant',
        'grant_id': grantId,
        'expires_at': _ts(expires),
        'idle_ttl': 1800,
      });
    }
    security.grants.touch(grantId);
    connection.linkControl.listen(
      (message) => _onLinkControl(link, security, message),
    );
    onEvent?.call(
      secured.tier == RemoteRequesterTier.preview ? 'previewing' : 'connected',
      link.requesterDeviceId,
    );
    onAuthenticated?.call(link);
    onChanged?.call();
  }

  Future<RemoteChannelAcceptance> _decideDeviceOpen(
    RemoteInboundLink link,
    RemoteLinkSecurity security,
    Map<String, Object?> params,
  ) async {
    final grantId = link.grantId!;
    if (!policy.accepting) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    if (policy.isDenied(link.requesterDeviceId)) {
      scheduleMicrotask(
        () => revoke(
          link,
          RemoteErrorCode.peerDenied,
          RemoteErrorCode.peerDenied,
        ),
      );
      throw const RemoteAccessException(RemoteErrorCode.peerDenied);
    }
    if (!security.grants.isValid(grantId, link.requesterDeviceId)) {
      scheduleMicrotask(
        () => revoke(
          link,
          RemoteErrorCode.grantRevoked,
          RemoteErrorCode.grantRevoked,
        ),
      );
      throw const RemoteAccessException(RemoteErrorCode.grantRevoked);
    }
    final kind = params['kind'] as String;
    final handler = _handlers[kind];
    if (handler == null) {
      throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
    }
    final feature = featureForOpen(kind, params);
    if (feature != null && !policy.features.contains(feature)) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    final attach =
        kind == RemoteChannelKind.attachTerminal ||
        kind == RemoteChannelKind.attachDesktop;
    // A preview link only ever watches a shared session (design §7.8a).
    if (link.tier == RemoteRequesterTier.preview &&
        (!attach || params['mode'] != 'view')) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    if (link.tier == RemoteRequesterTier.limited &&
        (kind == RemoteChannelKind.spawnConsole ||
            kind == RemoteChannelKind.spawnSession ||
            kind == RemoteChannelKind.sessionEnd ||
            (attach && params['mode'] != 'view'))) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    if (attach && !policy.sessionSync) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    if (policy.deviceChannelCount >= maxDeviceChannels) {
      throw const RemoteAccessException(RemoteErrorCode.channelLimit);
    }
    final acceptance = await handler.accept(
      RemoteInboundOpen(
        linkId: link.linkId,
        grantId: grantId,
        requesterDeviceId: link.requesterDeviceId,
        requesterPlatform: link.requesterPlatform,
        tier: link.tier,
        serverTerminated: false,
        params: params,
      ),
    );
    if (link.connection.isClosed || !policy.accepting) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    security.grants.touch(grantId);
    return acceptance;
  }

  /// Limited (Web) grants never take control (design §7.13), whatever the
  /// handler does: a control request is answered here and dropped.
  bool _filterCtrl(
    RemoteInboundLink link,
    MuxChannel channel,
    Map<String, Object?> message,
  ) {
    if (link.tier != RemoteRequesterTier.strong &&
        message['t'] == 'control' &&
        message['action'] == 'request') {
      unawaited(
        channel
            .sendControl({
              't': 'control',
              'state': 'denied',
              'holder': 'none',
              'code': RemoteErrorCode.featureOff,
            })
            .catchError((Object _) {}),
      );
      return false;
    }
    return true;
  }

  void _onLinkControl(
    RemoteInboundLink link,
    RemoteLinkSecurity security,
    Map<String, Object?> message,
  ) {
    if (message['t'] != 'server_grant.request') return;
    final connection = link.connection;
    String? denied;
    RemoteServerGrantIssue? issued;
    final protocol = message['protocol'];
    final host = message['host'];
    final port = message['port'];
    if (link.requesterPlatform != 'web' ||
        !policy.features.contains(RemoteFeature.egress) ||
        !_handlers.containsKey(RemoteChannelKind.egressTcp)) {
      denied = RemoteErrorCode.featureOff;
    } else if (!policy.accepting ||
        !security.grants.isValid(link.grantId!, link.requesterDeviceId)) {
      denied = RemoteErrorCode.featureOff;
    } else if (protocol is! String || host is! String || port is! int) {
      denied = RemoteErrorCode.targetForbidden;
    } else {
      try {
        issued = serverGrants.issue(
          grantId: link.grantId!,
          requesterDeviceId: link.requesterDeviceId,
          protocol: protocol,
          host: host,
          port: port,
        );
      } on RemoteAccessException catch (error) {
        denied = error.code;
      }
    }
    if (issued != null) {
      connection.sendLinkControl({
        't': 'server_grant',
        'token': issued.token,
        'expires_at': _ts(issued.expiresAt),
      });
    } else {
      connection.sendLinkControl({
        't': 'server_grant.denied',
        'code': denied ?? RemoteErrorCode.featureOff,
      });
    }
  }

  Future<void> _serveServerTerminated(
    RemoteInboundLink link,
    RemoteLinkSecurity? security,
  ) async {
    final connection = link.connection;
    final first = await _firstHello(connection);
    if (first == null) return;
    final message = _json(first);
    const fields = {'msg', 'v', 'link_id', 'token', 'on_behalf_of', 'protocol'};
    if (message == null ||
        message['msg'] != 'server_open' ||
        !message.keys.every(fields.contains) ||
        message.length != fields.length ||
        message['v'] != 1 ||
        message['link_id'] != link.linkId) {
      // Anything but one well-formed `server_open` first (for example a
      // client_hello) is a violation.
      connection.fail(RemoteErrorCode.protocolError);
      onEvent?.call('server_link_violation', link.requesterDeviceId);
      return;
    }
    final token = message['token'];
    final onBehalfOf = message['on_behalf_of'];
    final protocol = message['protocol'];
    RemoteServerGrantConsumption? consumed;
    if (security != null &&
        policy.accepting &&
        token is String &&
        onBehalfOf == link.requesterDeviceId &&
        protocol is String &&
        !policy.isDenied(link.requesterDeviceId)) {
      consumed = serverGrants.consume(
        token: token,
        onBehalfOf: onBehalfOf as String,
        protocol: protocol,
        grantValid: (grantId, deviceId) =>
            security.grants.isValid(grantId, deviceId),
      );
    }
    if (consumed == null) {
      _sendReject(connection, RemoteErrorCode.serverGrantInvalid);
      connection.fail(RemoteErrorCode.serverGrantInvalid);
      onEvent?.call('server_grant_invalid', link.requesterDeviceId);
      return;
    }
    final grant = security!.grants.grant(consumed.grantId);
    final boundGrant = consumed.grantId;
    security.grants.linkOpened(boundGrant);
    unawaited(
      connection.done.then((_) => security.grants.linkClosed(boundGrant)),
    );
    link
      ..grantId = consumed.grantId
      ..serverGrant = consumed.use
      ..tier = grant?.tier ?? RemoteRequesterTier.limited
      ..requesterPlatform = 'web'
      ..authenticatedAt = clock.now();
    final mux = connection.mux;
    mux.onOpen = (id, payload) =>
        _decideServerOpen(link, security, id, payload);
    mux.onAccepted = (channel, acceptance) =>
        _run(link, channel, acceptance, security, endsLink: true);
    mux.ctrlFilter = (channel, message) {
      if (message['t'] == 'eof') return true;
      connection.fail(RemoteErrorCode.protocolError);
      return false;
    };
    connection.sendHello(encodeJsonBody({'msg': 'server_ok'}));
    // From here on any HELLO (a client_hello after server_ok included) is a
    // violation, and frames are plaintext.
    connection.secure(null);
    connection.linkControl.listen((_) {
      // Any channel-0 CTRL from the server endpoint is a violation.
      connection.fail(RemoteErrorCode.protocolError);
    });
    onEvent?.call('server_link', link.requesterDeviceId);
    onAuthenticated?.call(link);
    onChanged?.call();
  }

  Future<RemoteChannelAcceptance> _decideServerOpen(
    RemoteInboundLink link,
    RemoteLinkSecurity security,
    int channelId,
    Map<String, Object?> params,
  ) async {
    if (link._egressOpened ||
        channelId != 1 ||
        params['kind'] != RemoteChannelKind.egressTcp) {
      throw const RemoteLinkViolation();
    }
    link._egressOpened = true;
    final handler = _handlers[RemoteChannelKind.egressTcp];
    if (handler == null) throw const RemoteLinkViolation();
    if (!policy.accepting) {
      throw const RemoteAccessException(RemoteErrorCode.remoteAccessOff);
    }
    if (policy.isDenied(link.requesterDeviceId) ||
        !security.grants.isValid(link.grantId!, link.requesterDeviceId)) {
      throw const RemoteAccessException(RemoteErrorCode.grantRevoked);
    }
    if (policy.deviceChannelCount >= maxDeviceChannels) {
      throw const RemoteAccessException(RemoteErrorCode.channelLimit);
    }
    return handler.accept(
      RemoteInboundOpen(
        linkId: link.linkId,
        grantId: link.grantId!,
        requesterDeviceId: link.requesterDeviceId,
        requesterPlatform: 'web',
        tier: link.tier,
        serverTerminated: true,
        params: params,
        serverGrant: link.serverGrant,
      ),
    );
  }

  void _run(
    RemoteInboundLink link,
    MuxChannel channel,
    RemoteChannelAcceptance acceptance,
    RemoteLinkSecurity security, {
    bool endsLink = false,
  }) {
    final params = channel.info;
    final sessionId = params['session_id'] ?? acceptance.info['session_id'];
    final host = link.serverGrant?.host ?? params['host'];
    final port = link.serverGrant?.port ?? params['port'];
    final protocol =
        (link.serverGrant?.protocol ??
                params['protocol'] ??
                acceptance.info['protocol'])
            as String?;
    link.channels[channel.id] = RemoteInboundChannelView(
      channelId: channel.id,
      kind: channel.kind,
      openedAt: clock.now(),
      protocol: protocol,
      sessionId: sessionId is String ? sessionId : null,
      hostLabel: host is String
          ? _hostLabel(host, port is int ? port : null, protocol)
          : null,
      controlling: acceptance.info['controller'] == 'you',
    );
    link._live.add(channel);
    onChanged?.call();
    unawaited(
      channel.done.then((_) {
        link.channels.remove(channel.id);
        link._live.remove(channel);
        final grantId = link.grantId;
        if (grantId != null) security.grants.touch(grantId);
        onChanged?.call();
        if (endsLink && !link.connection.isClosed) link.connection.close();
      }),
    );
    unawaited(() async {
      try {
        await acceptance.run(channel);
      } on Object {
        // The handler owns its errors; the channel is closed below.
      }
      if (!channel.isClosed) await channel.close();
    }());
  }

  /// The saved Host name for [host]:[port] when this device has one,
  /// otherwise `host:port`.
  String _hostLabel(String host, int? port, String? protocol) {
    String? saved;
    try {
      saved = resolveHostLabel?.call(host, port, protocol);
    } on Object {
      saved = null;
    }
    if (saved != null && saved.trim().isNotEmpty) return saved;
    return port == null ? host : '$host:$port';
  }

  /// Closes [link] after a revocation: CTRL `revoked` (device links), then
  /// LINK_CLOSE [linkCode].
  void revoke(RemoteInboundLink link, String revokedCode, String linkCode) {
    final connection = link.connection;
    if (connection.isClosed) return;
    if (!link.serverTerminated && connection.isSecured) {
      try {
        connection.sendLinkControl({'t': 'revoked', 'code': revokedCode});
      } on Object {
        // Closing anyway.
      }
    }
    connection.fail(linkCode);
  }

  void revokeWhere(
    bool Function(RemoteInboundLink link) test,
    String revokedCode,
    String linkCode,
  ) {
    for (final link in _links.values.toList()) {
      if (test(link)) revoke(link, revokedCode, linkCode);
    }
  }

  /// A grant ended (revoked or expired): close every link bound to it,
  /// server-terminated links included.
  void grantEnded(String grantId) => revokeWhere(
    (link) => link.grantId == grantId,
    RemoteErrorCode.grantRevoked,
    RemoteErrorCode.grantRevoked,
  );

  /// Closes every link at once with [code] (Remote Access off, lock).
  void closeAll(String code) {
    for (final link in _links.values.toList()) {
      if (link.authenticated) {
        revoke(link, code, code);
      } else {
        link.connection.fail(code);
      }
    }
  }

  /// Disconnect (I9): closes one link; its grant survives.
  bool disconnect(String linkId) {
    final link = _links[linkId];
    if (link == null) return false;
    link.connection.close();
    return true;
  }

  static String _ts(DateTime value) =>
      '${value.toUtc().toIso8601String().split('.').first.replaceAll('Z', '')}Z';

  /// For debugging output only; never includes secrets.
  String describeForLog() =>
      jsonEncode({'links': _links.length, 'channels': channelCount});
}
