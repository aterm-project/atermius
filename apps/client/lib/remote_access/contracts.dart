// Remote-access contracts shared by every client slice. Byte-identical copy
// of docs/REMOTE-ACCESS-DESIGN.md §21.2; change it only there.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

abstract final class RemoteAccessProtocol {
  static const capability = 'remote_access';
  static const serverDesktopCapability = 'remote_access_server_desktop';
  static const serverDesktopGatewayCapability = 'server_desktop';
  static const controlPath = 'remote/v1/control';
  static const linkPath = 'remote/v1/link';
  static const desktopPath = 'remote/v1/desktop';
  static const frameVersion = 1;
  static const headerBytes = 14;
  static const maxFramePayload = 32768;
  static const maxOpenChannelsPerLink = 16;
  /// Directory under the app-support directory (§16).
  static const storageDirectory = 'remote-access-v1';
  /// Method channel implemented by C8 on iOS and macOS (§16).
  static const backupExclusionChannel = 'atermius/backup_exclusion';
}

abstract final class RemoteChannelKind {
  static const egressTcp = 'egress.tcp';
  static const attachTerminal = 'attach.terminal';
  static const attachDesktop = 'attach.desktop';
  /// Reserved; v1 targets reject it with UNSUPPORTED_KIND (I33).
  static const attachFilesReserved = 'attach.files';
  static const spawnConsole = 'spawn.console';

  /// A saved SSH or Telnet Host opened as a tab on the target (design §7.7a).
  static const spawnSession = 'spawn.session';
  static const listSerialPorts = 'list.serial_ports';
  static const sessionEnd = 'session.end';
}

abstract final class RemoteFeature {
  static const egress = 'egress';
  static const console = 'console';
  static const serial = 'serial';
  static const attachTerminal = 'attach_terminal';
  static const attachDesktop = 'attach_desktop';
  static const serverDesktop = 'server_desktop';

  /// The target opens saved SSH/Telnet Hosts itself (`spawn.session`).
  static const spawnSession = 'spawn_session';

  /// The target answers `client_hello{mode: preview}`: a PIN-less,
  /// view-only link that shows its shared sessions as live thumbnails
  /// (design §7.8a).
  static const sessionPreview = 'session_preview';
}

/// Stable codes shared by HTTP errors, handshake rejects, channel REJECT,
/// LINK_CLOSE and client-local UI errors. UI text is mapped in C2's
/// remote_access_l10n.dart.
abstract final class RemoteErrorCode {
  static const disabled = 'REMOTE_ACCESS_DISABLED';
  static const deviceNotFound = 'REMOTE_DEVICE_NOT_FOUND';
  static const linkPendingGone = 'REMOTE_LINK_PENDING_GONE';
  static const loop = 'REMOTE_LOOP';
  static const targetOffline = 'REMOTE_TARGET_OFFLINE';
  static const remoteAccessOff = 'REMOTE_ACCESS_OFF';
  static const deviceLocked = 'DEVICE_LOCKED';
  static const instanceGone = 'REMOTE_INSTANCE_GONE';
  static const featureUnavailable = 'REMOTE_FEATURE_UNAVAILABLE';
  static const limitReached = 'REMOTE_LIMIT_REACHED';
  static const rateLimited = 'REMOTE_RATE_LIMITED';
  static const busy = 'REMOTE_BUSY';
  /// Link pairing timed out (HTTP/close reason).
  static const targetTimeout = 'REMOTE_TARGET_TIMEOUT';
  static const accountMismatch = 'ACCOUNT_MISMATCH';
  static const peerUnknown = 'PEER_UNKNOWN';
  static const peerKeyChanged = 'PEER_KEY_CHANGED';
  static const peerDenied = 'PEER_DENIED';
  static const peerNotAllowed = 'PEER_NOT_ALLOWED';
  /// A preview handshake from a device the target has not authenticated
  /// in full under its current revocation epoch and PIN (design §7.8a).
  static const previewNotAllowed = 'PREVIEW_NOT_ALLOWED';
  static const helloReplayed = 'HELLO_REPLAYED';
  static const badSignature = 'BAD_SIGNATURE';
  static const unsupportedSuite = 'UNSUPPORTED_SUITE';
  static const grantUnknown = 'GRANT_UNKNOWN';
  static const grantRevoked = 'GRANT_REVOKED';
  static const pinRequired = 'PIN_REQUIRED';
  static const pinInvalid = 'PIN_INVALID';
  static const pinLocked = 'PIN_LOCKED';
  static const pinHardLocked = 'PIN_HARD_LOCKED';
  static const pinChanged = 'PIN_CHANGED';
  static const pinCancelled = 'PIN_CANCELLED';
  static const pinAttemptsExhausted = 'PIN_ATTEMPTS_EXHAUSTED';
  static const targetUnverified = 'TARGET_UNVERIFIED';
  static const unverifiedDeclined = 'UNVERIFIED_DECLINED';
  static const handshakeRateLimited = 'HANDSHAKE_RATE_LIMITED';
  static const handshakeTimeout = 'HANDSHAKE_TIMEOUT';
  static const unsupportedKind = 'UNSUPPORTED_KIND';
  static const featureOff = 'FEATURE_OFF';
  static const sessionNotFound = 'SESSION_NOT_FOUND';
  static const sessionNotAttachable = 'SESSION_NOT_ATTACHABLE';
  static const targetForbidden = 'TARGET_FORBIDDEN';
  static const targetUnreachable = 'TARGET_UNREACHABLE';
  /// Egress connect timeout (channel REJECT), not the pairing timeout.
  static const egressTimeout = 'TARGET_TIMEOUT';
  static const dnsFailed = 'DNS_FAILED';
  static const serialBusy = 'SERIAL_BUSY';
  static const serialUnavailable = 'SERIAL_UNAVAILABLE';
  static const consoleUnsupported = 'CONSOLE_UNSUPPORTED';

  /// `spawn.session`: the Host is not in the Vault the target has open.
  static const hostNotFound = 'HOST_NOT_FOUND';

  /// `spawn.session`: the target has the Host but cannot open it itself.
  static const hostUnavailable = 'HOST_UNAVAILABLE';
  static const channelLimit = 'CHANNEL_LIMIT';
  static const limit = 'LIMIT';
  static const controlBusy = 'CONTROL_BUSY';
  static const serverGrantInvalid = 'SERVER_GRANT_INVALID';
  static const slowConsumer = 'SLOW_CONSUMER';
  static const protocolError = 'PROTOCOL_ERROR';
  static const linkClosed = 'LINK_CLOSED';
  static const internal = 'INTERNAL';
  // Client-local (never on the wire).
  static const passwordInvalid = 'PASSWORD_INVALID';
  static const platformUnsupported = 'PLATFORM_UNSUPPORTED';
  static const noAccount = 'NO_ACCOUNT';
  static const serverSourceUnconfirmed = 'SERVER_SOURCE_UNCONFIRMED';
}

class RemoteAccessException implements Exception {
  const RemoteAccessException(
    this.code, {
    this.retryAfter,
    this.attemptsLeft,
    this.deviceId,
  });

  final String code;
  final Duration? retryAfter;
  final int? attemptsLeft;
  final String? deviceId;

  @override
  String toString() => 'RemoteAccessException($code)';
}

enum RemoteSessionProtocol { ssh, telnet, rdp, vnc, console, serial, adb }

enum RemoteSessionKind { host, quick, console }

enum RemoteSessionState { connecting, connected, reconnecting, disconnected }

enum RemoteSessionVia { local, server, device }

@immutable
class RemoteSessionInfo {
  const RemoteSessionInfo({
    required this.sessionId,
    required this.protocol,
    required this.kind,
    required this.state,
    required this.attachable,
    required this.via,
    required this.startedAt,
    this.instanceId,
    this.vaultId,
    this.hostId,
    this.viewers = 0,
    this.remoteController = false,
    this.spawnedBy,
    this.labelCt,
    this.label,
  });

  final String sessionId;
  final RemoteSessionProtocol protocol;
  final RemoteSessionKind kind;
  final RemoteSessionState state;
  final bool attachable;
  final RemoteSessionVia via;
  final DateTime startedAt;
  /// Filled in from the server view; null in a target's own report.
  final String? instanceId;
  final String? vaultId;
  final String? hostId;
  final int viewers;
  final bool remoteController;
  final String? spawnedBy;
  /// Sealed node label (protocol §8), as sent on the wire.
  final String? labelCt;
  /// Opened locally from [labelCt] by the directory; never serialized.
  final String? label;

  RemoteSessionInfo withLabel(String? value) => RemoteSessionInfo(
    sessionId: sessionId,
    protocol: protocol,
    kind: kind,
    state: state,
    attachable: attachable,
    via: via,
    startedAt: startedAt,
    instanceId: instanceId,
    vaultId: vaultId,
    hostId: hostId,
    viewers: viewers,
    remoteController: remoteController,
    spawnedBy: spawnedBy,
    labelCt: labelCt,
    label: value,
  );

  Map<String, Object?> toJson() => {
    'session_id': sessionId,
    'protocol': protocol.name,
    'kind': kind.name,
    'state': state.name,
    'attachable': attachable,
    'via': via.name,
    'started_at': startedAt.toUtc().toIso8601String(),
    'vault_id': vaultId,
    'host_id': hostId,
    'viewers': viewers,
    'remote_controller': remoteController,
    'spawned_by': spawnedBy,
    'label_ct': labelCt,
  };

  static RemoteSessionInfo fromJson(Map<String, Object?> json) {
    T pick<T extends Enum>(List<T> values, Object? name) =>
        values.firstWhere(
          (value) => value.name == name,
          orElse: () => throw const FormatException('remote session enum'),
        );
    return RemoteSessionInfo(
      sessionId: json['session_id']! as String,
      protocol: pick(RemoteSessionProtocol.values, json['protocol']),
      kind: pick(RemoteSessionKind.values, json['kind']),
      state: pick(RemoteSessionState.values, json['state']),
      attachable: json['attachable']! as bool,
      via: pick(RemoteSessionVia.values, json['via']),
      startedAt: DateTime.parse(json['started_at']! as String),
      instanceId: json['instance_id'] as String?,
      vaultId: json['vault_id'] as String?,
      hostId: json['host_id'] as String?,
      viewers: (json['viewers'] as int?) ?? 0,
      remoteController: (json['remote_controller'] as bool?) ?? false,
      spawnedBy: json['spawned_by'] as String?,
      labelCt: json['label_ct'] as String?,
    );
  }
}

enum RemoteDeviceAvailability {
  available,
  offline,
  remoteAccessOff,
  locked,
  pinLocked,
  unknownDevice,
}

@immutable
class RemoteDeviceView {
  const RemoteDeviceView({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.online,
    required this.remoteAccessEnabled,
    required this.locked,
    required this.sessionSync,
    required this.pinRequired,
    required this.pinLocked,
    required this.features,
    required this.sessions,
    required this.isSelf,
    required this.keyFingerprint,
    this.lastOnlineAt,
    this.primaryInstanceId,
    this.advertVerified = false,
    this.keyConfirmed = false,
  });

  final String deviceId;
  final String name;
  final String platform;
  final bool online;
  final bool remoteAccessEnabled;
  final bool locked;
  final bool sessionSync;
  final bool pinRequired;
  final bool pinLocked;
  final Set<String> features;
  final List<RemoteSessionInfo> sessions;
  final bool isSelf;
  /// Short fingerprint of the pinned key (protocol §10.9).
  final String keyFingerprint;
  final DateTime? lastOnlineAt;
  final String? primaryInstanceId;
  /// True once the advert signature was verified with the pinned key and
  /// its seq is not lower than the highest seq seen for this device.
  final bool advertVerified;
  /// The pinned key came from enrollment, a PIN handshake or a user
  /// confirmation (protocol §10.9 `confirmed`).
  final bool keyConfirmed;

  /// A device that locked its workspace closes its control socket right
  /// after the `locked: true` advert, so its stored advert decides: it
  /// shows as Locked, not Offline (§7.3b).
  RemoteDeviceAvailability get availability {
    if (!remoteAccessEnabled) return RemoteDeviceAvailability.remoteAccessOff;
    if (locked) return RemoteDeviceAvailability.locked;
    if (!online) return RemoteDeviceAvailability.offline;
    if (pinLocked) return RemoteDeviceAvailability.pinLocked;
    return RemoteDeviceAvailability.available;
  }
}

@immutable
class RemoteTargetRef {
  const RemoteTargetRef(this.deviceId, {this.instanceId});
  final String deviceId;
  /// Null selects the target's primary instance (egress, spawn).
  final String? instanceId;
}

abstract interface class RemoteDirectorySubscription {
  void cancel();
}

/// Account devices that ever advertised remote access (C2). Notifies on
/// change.
abstract interface class RemoteDirectory implements Listenable {
  bool get serverSupported;
  List<RemoteDeviceView> get devices;
  RemoteDeviceView? device(String deviceId);
  DateTime? get fetchedAt;
  Future<void> refresh();
  /// Keeps a control socket subscribed to `device.changed` until cancelled.
  RemoteDirectorySubscription subscribe();
}

/// One multiplexed, flow-controlled stream inside an authenticated link.
/// The same interface is used on the requester and the target side.
abstract interface class RemoteChannel {
  int get id;
  String get kind;
  /// Decrypted ACCEPT payload (requester side) or OPEN payload (target side).
  Map<String, Object?> get info;
  /// Incoming DATA payloads. Credit is returned only after a listener has
  /// received a chunk. A paused subscription stops returning credit, which
  /// gives backpressure.
  Stream<Uint8List> get data;
  /// Completes when the payload is within credit and handed to the link
  /// writer. Splits payloads larger than [RemoteAccessProtocol.maxFramePayload].
  Future<void> send(Uint8List bytes);
  /// Channel-scoped CTRL messages (JSON objects with a `t` field).
  Stream<Map<String, Object?>> get control;
  Future<void> sendControl(Map<String, Object?> message);
  /// Completes with the close reason code when the channel is closed.
  Future<String> get done;
  bool get isClosed;
  Future<void> close([String reason = 'closed']);
}

/// What a requester-side prompt asks the user (protocol §10.2, §10.3).
enum RemotePromptKind {
  /// Enter the target's PIN. Return the PIN, or null to cancel.
  pin,
  /// First contact with a key learnt from the directory. Return any
  /// non-null value to continue, null to decline.
  unverifiedDevice,
  /// The target answered without a PIN after a PIN handshake succeeded
  /// before. Return any non-null value to continue, null to decline.
  pinTurnedOff,
  /// Informational: waiting for the target's user to allow this device.
  /// The returned future is ignored; the prompt is dismissed when the
  /// handshake moves on.
  awaitingApproval,
}

@immutable
class RemotePinRequest {
  const RemotePinRequest({
    required this.kind,
    required this.deviceId,
    required this.deviceName,
    required this.keyFingerprint,
    this.lastError,
    this.attemptsLeft,
    this.retryAfter,
  });

  final RemotePromptKind kind;
  final String deviceId;
  final String deviceName;
  final String keyFingerprint;
  /// Null on the first prompt, otherwise a [RemoteErrorCode] (PIN_INVALID…).
  final String? lastError;
  final int? attemptsLeft;
  final Duration? retryAfter;
}

/// Answers a [RemotePinRequest] (see [RemotePromptKind] for the meaning of
/// the result). Must be pane-scoped: the opener passes the prompt of the
/// tab that is connecting. Never answerable through MCP.
typedef RemotePinPrompt = Future<String?> Function(RemotePinRequest request);

/// Target side: A's local user is asked to allow a requester (§7.13).
@immutable
class RemoteAllowRequest {
  const RemoteAllowRequest({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.keyFingerprint,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final String keyFingerprint;
  bool get web => platform == 'web';
}

/// True allows, false denies, null (dismissed, no UI, 60 s timeout) refuses
/// without persisting anything.
typedef RemoteAllowPrompt = Future<bool?> Function(RemoteAllowRequest request);

/// Requester-side API (C2) used by egress/attach adapters and UI.
abstract interface class RemoteAccessRequester {
  RemoteDirectory get directory;

  /// Reuses or creates an authenticated link (prompting when needed) and
  /// opens one channel. Throws [RemoteAccessException].
  Future<RemoteChannel> openChannel(
    RemoteTargetRef target,
    Map<String, Object?> open, {
    RemotePinPrompt? pinPrompt,
    Future<void>? cancel,
  });

  /// Asks the target for a one-use server grant token (§7.9b). Web only.
  Future<String> requestServerGrant(
    RemoteTargetRef target, {
    required String protocol,
    required String host,
    required int port,
    RemotePinPrompt? pinPrompt,
  });
}

/// `strong`: full access. `limited`: Web requesters, view-only attach and
/// egress (design §7.13). `preview`: a PIN-less preview link, which may only
/// attach in view mode (design §7.8a).
enum RemoteRequesterTier { strong, limited, preview }

/// Host and port bound into a consumed server grant token.
@immutable
class RemoteServerGrantUse {
  const RemoteServerGrantUse({
    required this.protocol,
    required this.host,
    required this.port,
  });

  final String protocol;
  final String host;
  final int port;
}

/// Target side: an OPEN that passed link authentication and the C2
/// dispatcher invariants.
@immutable
class RemoteInboundOpen {
  const RemoteInboundOpen({
    required this.linkId,
    required this.grantId,
    required this.requesterDeviceId,
    required this.requesterPlatform,
    required this.tier,
    required this.serverTerminated,
    required this.params,
    this.serverGrant,
  });

  final String linkId;
  /// The grant of the link. For a server-terminated link, the grant the
  /// consumed server grant token was issued under. Never null.
  final String grantId;
  final String requesterDeviceId;
  final String requesterPlatform;
  final RemoteRequesterTier tier;
  /// Only `egress.tcp` may ever see true; every other handler must throw
  /// RemoteAccessException(RemoteErrorCode.unsupportedKind).
  final bool serverTerminated;
  /// Decrypted (or, server-terminated, plaintext) OPEN payload incl. `kind`.
  final Map<String, Object?> params;
  /// Set exactly when [serverTerminated]; the egress target comes from here.
  final RemoteServerGrantUse? serverGrant;
}

@immutable
class RemoteChannelAcceptance {
  const RemoteChannelAcceptance({
    required this.info,
    required this.window,
    required this.run,
  });

  /// ACCEPT payload, excluding `window`, which is set from [window].
  final Map<String, Object?> info;
  final int window;
  /// Drives the accepted channel until it ends. Must not end a pre-existing
  /// local session when the channel closes.
  final Future<void> Function(RemoteChannel channel) run;
}

/// Target-side handler registered per channel kind (C3, C4 and C5 register).
abstract interface class RemoteChannelHandler {
  String get kind;
  /// Accepts, or throws [RemoteAccessException] (code goes into REJECT).
  /// Must re-check [RemoteInboundOpen.serverTerminated] and the tier.
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open);
}

/// Target side: sessions this instance reports (C4 implements).
abstract interface class RemoteSessionSource implements Listenable {
  List<RemoteSessionInfo> get sessions;
}

@immutable
class RemoteInboundChannelView {
  const RemoteInboundChannelView({
    required this.channelId,
    required this.kind,
    required this.openedAt,
    this.protocol,
    this.sessionId,
    this.hostLabel,
    this.controlling = false,
  });

  final int channelId;
  final String kind;
  final DateTime openedAt;
  final String? protocol;
  final String? sessionId;
  /// Resolved locally on A; never sent to the server.
  final String? hostLabel;
  final bool controlling;

  Map<String, Object?> toJson() => {
    'channel_id': channelId,
    'kind': kind,
    'opened_at': openedAt.toUtc().toIso8601String(),
    'protocol': protocol,
    'session_id': sessionId,
    'host_label': hostLabel,
    'controlling': controlling,
  };
}

/// One inbound link, as written by its owning instance to
/// `instances/<instance_id>.json` and aggregated by Settings.
@immutable
class RemoteInboundLinkView {
  const RemoteInboundLinkView({
    required this.linkId,
    required this.instanceId,
    required this.requesterDeviceId,
    required this.requesterName,
    required this.requesterPlatform,
    required this.keyFingerprint,
    required this.authenticatedAt,
    required this.pinVerified,
    required this.tier,
    required this.serverTerminated,
    required this.channels,
    required this.grantId,
  });

  final String linkId;
  final String instanceId;
  final String requesterDeviceId;
  final String requesterName;
  final String requesterPlatform;
  final String keyFingerprint;
  final DateTime authenticatedAt;
  final bool pinVerified;
  final RemoteRequesterTier tier;
  final bool serverTerminated;
  final List<RemoteInboundChannelView> channels;
  final String grantId;

  bool get web => requesterPlatform == 'web';
}

enum RemoteRequesterState { known, allowed, denied }

/// One entry of A's requester list (`settings.json.requesters`, §7.13).
@immutable
class RemoteRequesterView {
  const RemoteRequesterView({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.keyFingerprint,
    required this.state,
    this.decidedAt,
  });

  final String deviceId;
  final String name;
  final String platform;
  final String keyFingerprint;
  final RemoteRequesterState state;
  final DateTime? decidedAt;
}

enum RemotePinState { off, on, locked, hardLocked }

@immutable
class RemotePinStatus {
  const RemotePinStatus({
    required this.state,
    this.lockedUntil,
    this.consecutiveFailures = 0,
    this.generation = 0,
  });

  final RemotePinState state;
  final DateTime? lockedUntil;
  final int consecutiveFailures;
  /// Incremented by every set, change, disable and reset (§7.10).
  final int generation;

  bool get enabled => state != RemotePinState.off;
}

/// Target-side PIN record and lockout (C1), shared by every instance of the
/// device through pin.json under the `pin` lock. Never caches the verifier.
/// Never reachable from the network except through the SRP handshake in C1.
abstract interface class RemotePinAuthority {
  Future<RemotePinStatus> status();
  /// Fires when pin.json changes (any instance), within 1 s.
  Stream<RemotePinStatus> get changes;
  /// Throws FormatException when the PIN violates the policy (I10).
  Future<void> setPin(String pin);
  /// Local verification for Change/Disable. Counts toward the lockout.
  Future<bool> verify(String pin);
  Future<void> disable();
  /// Wipes the verifier and the counters. Callers must have completed
  /// local trusted authentication first (I11).
  Future<void> reset();
}

/// Transport for HELLO bodies (C2 provides it, C1 consumes it).
abstract interface class RemoteHandshakeTransport {
  /// The next HELLO body from the peer. Throws [RemoteAccessException]
  /// when the link closes.
  Future<Uint8List> receiveHello();
  void sendHello(Uint8List body);
}

@immutable
class RemoteLinkContext {
  const RemoteLinkContext({
    required this.linkId,
    required this.accountId,
    required this.selfDeviceId,
    required this.selfPlatform,
    required this.peerDeviceId,
    this.peerInstanceId,
    this.preview = false,
  });

  /// Canonical lowercase UUID.
  final String linkId;
  final String accountId;
  final String selfDeviceId;
  final String selfPlatform;
  final String peerDeviceId;
  /// Requester side: the target instance from `linked.peer.instance_id`.
  /// Resumption secrets are kept per target instance (grants are per
  /// instance, I12); null keys them by device only.
  final String? peerInstanceId;

  /// Requester side: a preview handshake (`client_hello{mode: preview}`,
  /// design §7.8a): no PIN, no prompt, view-only, never resumable.
  final bool preview;
}

/// Seals and opens post-handshake frames of one link (C1).
abstract interface class RemoteFrameCipher {
  /// [header] is the 14-byte frame header. Returns the frame body.
  Uint8List seal(Uint8List header, Uint8List plaintext);
  /// Verifies the tag and returns the plaintext. Throws
  /// [RemoteAccessException] with [RemoteErrorCode.protocolError].
  Uint8List open(Uint8List header, Uint8List body);
}

enum RemoteLinkAuth { none, approval, pin, resume, preview }

@immutable
class RemoteSecuredLink {
  const RemoteSecuredLink({
    required this.cipher,
    required this.auth,
    required this.tier,
    required this.peerPlatform,
    required this.grantId,
    this.grantExpiresAt,
    this.acceptGrant,
  });

  final RemoteFrameCipher cipher;
  final RemoteLinkAuth auth;
  final RemoteRequesterTier tier;
  /// Target side: the requester's effective platform ('web' if any source
  /// says so, protocol §10.1). Requester side: the target's platform.
  final String peerPlatform;
  /// Target side: always set (also for Web requesters, whose grant is not
  /// sent). Requester side: the resumed grant for `auth: resume`, otherwise
  /// null (a full handshake's grant arrives later as CTRL, see
  /// [acceptGrant]).
  final String? grantId;
  final DateTime? grantExpiresAt;
  /// Requester side, full handshake with a resumable grant offered
  /// (`policy.grant_ttl > 0`): C2 passes the target's channel-0 CTRL
  /// `{t: grant, ...}` (protocol §12) here once; C1 binds it to the
  /// resumption secret derived by this handshake. Null otherwise.
  final void Function(Map<String, Object?> grant)? acceptGrant;

  bool get pinVerified => auth == RemoteLinkAuth.pin;
}

@immutable
class RemoteGrantView {
  const RemoteGrantView({
    required this.grantId,
    required this.requesterDeviceId,
    required this.issuedAt,
    required this.expiresAt,
    required this.lastUsedAt,
    required this.pinVerified,
    required this.tier,
    required this.resumable,
  });

  final String grantId;
  final String requesterDeviceId;
  final DateTime issuedAt;
  final DateTime expiresAt;
  final DateTime lastUsedAt;
  final bool pinVerified;
  final RemoteRequesterTier tier;
  /// False for Web requesters.
  final bool resumable;
}

/// Target-side grants of one instance, in memory (C1).
abstract interface class RemoteGrantBook implements Listenable {
  List<RemoteGrantView> get active;
  bool isValid(String grantId, String requesterDeviceId);
  RemoteGrantView? grant(String grantId);
  void touch(String grantId);
  /// The idle lifetime (30 min; Web 60 s) runs only while a grant has no
  /// open link. `RemoteLinkSecurity.target` counts the link it returns;
  /// C2 calls [linkClosed] when that link closes, and [linkOpened] /
  /// [linkClosed] around a server-terminated link bound to the grant.
  void linkOpened(String grantId);
  void linkClosed(String grantId);
  void revoke(String grantId);
  void revokeDevice(String requesterDeviceId);
  void revokeAll();
  /// Grant ids as they are revoked or expire.
  Stream<String> get revoked;
}

/// Target side: the requester policy the handshake consults (C2 implements
/// it over settings.json; C1 calls it). See §7.13.
enum RemoteRequesterDecision { denied, allowed, unknown }

abstract interface class RemoteRequesterGate {
  /// Current persisted decision for [deviceId].
  Future<RemoteRequesterDecision> decision(String deviceId);
  /// Asks A's user (≤ 60 s). True persists `allowed`, false persists
  /// `denied`, null persists nothing.
  Future<bool?> approve(RemoteAllowRequest request);
  /// Records the requester as `known` (name, platform, fingerprint).
  Future<void> remember(RemoteAllowRequest request);

  /// Whether [deviceId] authenticated in full (PIN, approval or allowed)
  /// under [epoch] and PIN [generation], so it may preview without the PIN
  /// (design §7.8a).
  Future<bool> previewTrusted(
    String deviceId, {
    required int epoch,
    required int generation,
  });

  /// Records a full authentication of [deviceId] under [epoch] and PIN
  /// [generation] (see [previewTrusted]).
  Future<void> trustPreview(
    String deviceId, {
    required int epoch,
    required int generation,
  });
}

/// Requester side: what C knows about the target before the handshake.
@immutable
class RemotePeerExpectation {
  const RemotePeerExpectation({
    required this.peerName,
    required this.advertPinRequired,
  });

  final String peerName;
  /// From the highest-seq advert verified against the pinned key.
  final bool advertPinRequired;
}

/// Link handshake engine (C1). C2 runs it once per link before any
/// non-HELLO frame. Signing keys, peer key pins, the PIN authority, the
/// replay guard and the grant book are bound at construction.
abstract interface class RemoteLinkSecurity {
  /// Throws RemoteAccessException with PIN_REQUIRED when the downgrade
  /// rules fail; C2's LinkPool then refreshes the directory once and
  /// retries once on a new link (§7.5).
  Future<RemoteSecuredLink> requester({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemotePeerExpectation expectation,
    RemotePinPrompt? pinPrompt,
  });

  Future<RemoteSecuredLink> target({
    required RemoteLinkContext context,
    required RemoteHandshakeTransport transport,
    required RemoteRequesterGate gate,
  });

  RemoteGrantBook get grants;

  /// Requester side: forget cached resumption secrets for [peerDeviceId]
  /// (all of them when null).
  void forgetResumption([String? peerDeviceId]);
}

enum RemoteAccessConnectionState {
  off,
  unavailable,
  locked,
  connecting,
  online,
  offline,
}

/// Settings surface (C2 implements, C6 renders). Every mutation is written
/// to the shared files and reaches every instance of the device (I15).
abstract interface class RemoteAccessSettingsApi implements Listenable {
  /// Account workspace, `remote_access` capability, platform can be target.
  bool get available;
  /// Null when available, otherwise a [RemoteErrorCode] such as
  /// PLATFORM_UNSUPPORTED, NO_ACCOUNT or REMOTE_ACCESS_DISABLED.
  String? get unavailableReason;
  bool get foregroundOnly;
  bool get remoteAccessEnabled;
  bool get sessionSyncEnabled;
  RemoteAccessConnectionState get connectionState;
  RemotePinStatus get pinStatus;
  String get deviceName;
  /// Short fingerprint of this device's signing key.
  String get keyFingerprint;
  /// Aggregated from every instance of this device.
  List<RemoteInboundLinkView> get inboundLinks;
  List<RemoteRequesterView> get requesters;
  Future<void> setRemoteAccessEnabled(bool enabled);
  Future<void> setSessionSyncEnabled(bool enabled);
  Future<void> setDeviceName(String name);
  Future<void> enablePin(String newPin);
  Future<void> changePin(String currentPin, String newPin);
  /// Exactly one of [currentPin] or [accountPassword] must be given.
  Future<void> disablePin({String? currentPin, String? accountPassword});
  /// Throws RemoteAccessException(RemoteErrorCode.passwordInvalid).
  Future<void> resetPin({required String accountPassword, String? newPin});
  /// Closes one link wherever it lives (I9); its grant survives.
  Future<void> disconnectLink(String linkId);
  /// Denies the device (persisted) and closes its links everywhere.
  Future<void> revokeDevice(String deviceId);
  /// Allow (also "Allow again"): persists `allowed`.
  Future<void> allowDevice(String deviceId);
  /// Revokes every grant and denies every known requester.
  Future<void> revokeAll();
}

/// Device-level startup settings (C8 implements, C6 renders).
abstract interface class AppBackgroundSettingsApi implements Listenable {
  bool get backgroundSupported;
  bool get autoStartSupported;
  bool get background;
  bool get autoStart;
  /// Null, or 'ios_foreground_only' / 'web_unsupported' /
  /// 'android_notification_required'.
  String? get platformNote;
  Future<bool> setBackground(bool enabled);
  /// Refused (returns false) while [background] is false.
  Future<bool> setAutoStart(bool enabled);
}

/// Keeps the app process alive in the background for a named reason
/// (C8 implements; C2 acquires 'remote_access' while Remote Access is on
/// and the workspace is unlocked).
abstract interface class BackgroundKeepAlive {
  void acquire(String reason);
  void release(String reason);
  /// True once the background notification's Stop (Android) ended every
  /// reason for the current run (§11): C2 then keeps remote access offline
  /// until the next launch, without changing the stored settings.
  bool get stoppedThisRun;
  /// Notifies when [stoppedThisRun] may have changed.
  Listenable get runStopped;
}

/// Set once by main.dart (C8) to AppBackgroundController.instance, so C2
/// never imports C8. Null in tests and on Web.
abstract final class BackgroundKeepAliveRegistry {
  static BackgroundKeepAlive? instance;
}
