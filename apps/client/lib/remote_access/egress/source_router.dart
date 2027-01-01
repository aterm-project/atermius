// Connection Source → transport (design §13.3, §7.6, §7.9; I27, I28, I30).
// Pure: AppController.openTerminalTab asks it once per attempt, and an
// unavailable source never falls back to another one.
import 'package:flutter/foundation.dart';

import '../../domain/connection_source.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../contracts.dart';
import '../core/remote_access_l10n.dart';

/// Server capability of the relay (`/relay/v1/connect`).
const remoteSourceRelayCapability = 'relay';

/// Server capability of Server Sync (server-held SSH PTY).
const remoteSourceCloudSshCapability = 'cloud_ssh';

/// Client-local failure codes of [SourceRouter] (never on the wire).
abstract final class RemoteSourceError {
  /// The server lacks the capability a Server source needs.
  static const serverUnavailable = 'SERVER_SOURCE_UNAVAILABLE';

  /// A browser cannot reach this desktop through the device: the server or
  /// the device does not offer the server bridge (§7.9b).
  static const desktopBridgeUnavailable = 'REMOTE_DESKTOP_BRIDGE_UNAVAILABLE';

  /// A browser cannot route a desktop's jump host through a device.
  static const desktopJumpInBrowser = 'REMOTE_DESKTOP_JUMP_IN_BROWSER';
}

enum RemoteSourceRoute {
  /// This device dials (Web: the relay / desktop gateway as today).
  local,

  /// The server dials: Server Sync, relay or the server desktop gateway.
  server,

  /// A remote client dials through `egress.tcp`.
  device,
}

@immutable
class RemoteSourcePlan {
  const RemoteSourcePlan({
    required this.source,
    required this.route,
    this.deviceId,
    this.deviceName,
    this.serverSync = false,
    this.requiresServerAck = false,
    this.desktopBridge = false,
    this.errorCode,
  });

  /// The explicit source after the I28 identity rule (null: unset).
  final HostConnectionSource? source;
  final RemoteSourceRoute route;

  /// The remote client of a [RemoteSourceRoute.device] plan.
  final String? deviceId;
  final String? deviceName;

  /// Open through Server Sync (`openServerSyncTab`).
  final bool serverSync;

  /// An explicit Server source: credentials go to the server only after
  /// this device acknowledged it for the host (I35).
  final bool requiresServerAck;

  /// Web RDP/VNC through a remote client: the server-terminated bridge.
  final bool desktopBridge;

  /// Set when the source cannot be used: the tab shows the error and
  /// nothing is dialled. A [RemoteErrorCode] or a [RemoteSourceError].
  final String? errorCode;

  bool get available => errorCode == null;
}

/// What the router needs to know about this client and the server.
@immutable
class RemoteSourceContext {
  const RemoteSourceContext({
    required this.web,
    required this.selfDeviceId,
    required this.serverCapabilities,
    required this.cloudSshStartable,
    required this.requesterUnavailable,
    required this.device,
    this.allowServerSync = true,
  });

  /// The server-hosted browser client.
  final bool web;
  final String? selfDeviceId;
  final Set<String> serverCapabilities;

  /// `canStartCloudSsh(host)`: SSH without jump host, port forwards or
  /// certificate, and Server Sync available in this Vault.
  final bool cloudSshStartable;

  /// Null when the requester side of Remote Access works here, otherwise
  /// why not (a [RemoteErrorCode]).
  final String? requesterUnavailable;

  /// The directory entry of a device, or null when it is unknown.
  final RemoteDeviceView? Function(String deviceId) device;

  /// False for paths that need a client-side connection (saved Workspace
  /// panes, retries of an existing tab): never Server Sync.
  final bool allowServerSync;
}

/// A server source can select an account-owned SSH window, a byte stream,
/// or the desktop gateway. Unavailable never means "try local instead".
enum ServerTransport { cloudSsh, relay, desktop }

abstract final class SourceRouter {
  /// Used for both editor availability and opening an actual session. At
  /// connect time [allowCloudSsh] includes Host and operation restrictions.
  static ServerTransport? serverTransport(
    HostProtocol protocol,
    Iterable<String> capabilities, {
    required bool allowCloudSsh,
  }) {
    if (!protocol.isTerminal && protocol != HostProtocol.adb) {
      return capabilities.contains(
            RemoteAccessProtocol.serverDesktopGatewayCapability,
          )
          ? ServerTransport.desktop
          : null;
    }
    if (protocol == HostProtocol.ssh &&
        allowCloudSsh &&
        capabilities.contains(remoteSourceCloudSshCapability)) {
      return ServerTransport.cloudSsh;
    }
    return capabilities.contains(remoteSourceRelayCapability)
        ? ServerTransport.relay
        : null;
  }

  /// Only a refusal specific to opening a tab allows reuse of the same
  /// device as a TCP egress. Authorization and connection failures propagate.
  static String? spawnRefusalFallback(String code) {
    final l10n = currentL10n;
    return switch (code) {
      RemoteErrorCode.unsupportedKind ||
      RemoteErrorCode.featureOff => l10n.remoteSpawnReasonOlder,
      RemoteErrorCode.hostNotFound => l10n.remoteSpawnReasonNotFound,
      RemoteErrorCode.hostUnavailable => l10n.remoteSpawnReasonUnavailable,
      RemoteErrorCode.channelLimit => l10n.remoteSpawnReasonLimit,
      _ => null,
    };
  }

  static RemoteSourcePlan plan(
    HostRecord host,
    RemoteSourceContext context, {
    HostConnectionSource? override,
  }) {
    var source = override ?? HostConnectionSource.ofHost(host);
    final self = context.selfDeviceId?.toLowerCase();
    if (source?.kind == HostConnectionSourceKind.device &&
        self != null &&
        source!.deviceId == self) {
      source = HostConnectionSource.local; // I28: the identity case
    }
    final capabilities = context.serverCapabilities;
    final ssh = host.protocol == HostProtocol.ssh;
    final desktop =
        !host.protocol.isTerminal && host.protocol != HostProtocol.adb;
    switch (source?.kind) {
      case null || HostConnectionSourceKind.local:
        return RemoteSourcePlan(
          source: source,
          route: RemoteSourceRoute.local,
          // Today's rule: the browser's Local SSH is Server Sync.
          serverSync:
              ssh &&
              context.web &&
              context.allowServerSync &&
              context.cloudSshStartable,
        );
      case HostConnectionSourceKind.server:
        final transport = serverTransport(
          host.protocol,
          capabilities,
          allowCloudSsh: context.allowServerSync && context.cloudSshStartable,
        );
        return RemoteSourcePlan(
          source: source,
          route: RemoteSourceRoute.server,
          serverSync: transport == ServerTransport.cloudSsh,
          requiresServerAck: true,
          errorCode: transport == null
              ? RemoteSourceError.serverUnavailable
              : null,
        );
      case HostConnectionSourceKind.device:
        final deviceId = source!.deviceId!;
        final view = context.device(deviceId);
        RemoteSourcePlan failed(String code) => RemoteSourcePlan(
          source: source,
          route: RemoteSourceRoute.device,
          deviceId: deviceId,
          deviceName: view?.name,
          errorCode: code,
        );
        if (!capabilities.contains(RemoteAccessProtocol.capability)) {
          return failed(RemoteErrorCode.disabled);
        }
        final unavailable = context.requesterUnavailable;
        if (unavailable != null) return failed(unavailable);
        if (view == null) return failed(RemoteErrorCode.deviceNotFound);
        final availability = switch (view.availability) {
          RemoteDeviceAvailability.available => null,
          RemoteDeviceAvailability.offline => RemoteErrorCode.targetOffline,
          RemoteDeviceAvailability.remoteAccessOff =>
            RemoteErrorCode.remoteAccessOff,
          RemoteDeviceAvailability.locked => RemoteErrorCode.deviceLocked,
          // `pin_locked` covers a temporary lockout as well as a hard lock,
          // and a resumable grant still connects: the handshake says which
          // (PIN_LOCKED with the seconds left, or PIN_HARD_LOCKED).
          RemoteDeviceAvailability.pinLocked => null,
          RemoteDeviceAvailability.unknownDevice =>
            RemoteErrorCode.deviceNotFound,
        };
        if (availability != null) return failed(availability);
        if (!view.features.contains(RemoteFeature.egress)) {
          return failed(RemoteErrorCode.featureUnavailable);
        }
        var bridge = false;
        if (context.web &&
            host.protocol == HostProtocol.adb &&
            host.jumpHostId != null) {
          return failed(RemoteSourceError.desktopJumpInBrowser);
        }
        if (desktop && context.web) {
          if (host.jumpHostId != null) {
            return failed(RemoteSourceError.desktopJumpInBrowser);
          }
          if (!capabilities.contains(
                RemoteAccessProtocol.serverDesktopCapability,
              ) ||
              !view.features.contains(RemoteFeature.serverDesktop)) {
            return failed(RemoteSourceError.desktopBridgeUnavailable);
          }
          bridge = true;
        }
        return RemoteSourcePlan(
          source: source,
          route: RemoteSourceRoute.device,
          deviceId: deviceId,
          deviceName: view.name,
          desktopBridge: bridge,
        );
    }
  }
}

/// Ends of a connection through a remote client that are no refusal: the
/// destination or this device closed it, or the link went away without
/// naming a reason (the transport reports that itself).
const _ordinaryRemoteEgressEnds = {
  'eof',
  'closed',
  'ended',
  'detached',
  'replaced',
  RemoteErrorCode.linkClosed,
};

/// Whether an established connection through a remote client was ended by
/// that client with a reason of its own (Remote Access turned off, this
/// device revoked, its workspace locked …). The tab says so at once
/// (design §7.3) instead of at the next attempt.
bool remoteEgressEndIsRefusal(String? code) =>
    code != null && !_ordinaryRemoteEgressEnds.contains(code);

/// Refusals of a remote client that no automatic attempt can get past: this
/// device is denied or unknown there, a key or account does not match, the
/// user cancelled or used up the PIN prompt, or what was asked is not
/// offered. Automatic reconnects stop after one of them (each would be
/// another refused handshake); Reconnect and Retry still work. Temporary
/// states (offline, locked, PIN lockout, rate limits, Remote Access off, a
/// revoked grant that a PIN restores) keep the automatic attempts.
const remoteSourceFinalCodes = {
  RemoteErrorCode.disabled,
  RemoteErrorCode.deviceNotFound,
  RemoteErrorCode.loop,
  RemoteErrorCode.featureUnavailable,
  RemoteErrorCode.accountMismatch,
  RemoteErrorCode.peerUnknown,
  RemoteErrorCode.peerKeyChanged,
  RemoteErrorCode.peerDenied,
  RemoteErrorCode.peerNotAllowed,
  RemoteErrorCode.badSignature,
  RemoteErrorCode.unsupportedSuite,
  RemoteErrorCode.pinHardLocked,
  RemoteErrorCode.pinCancelled,
  RemoteErrorCode.pinAttemptsExhausted,
  RemoteErrorCode.targetUnverified,
  RemoteErrorCode.unverifiedDeclined,
  RemoteErrorCode.unsupportedKind,
  RemoteErrorCode.featureOff,
  RemoteErrorCode.targetForbidden,
};

/// Text for a failed [RemoteSourcePlan] code, or for a remote-access error
/// ([RemoteAccessException] or code) of a connection through a device.
String remoteSourceErrorText(
  Object error, {
  String? deviceName,
  String? hostName,
  AppLocalizations? l10n,
}) {
  final strings = l10n ?? currentL10n;
  final code = switch (error) {
    RemoteAccessException(:final code) => code,
    String value => value,
    _ => RemoteErrorCode.internal,
  };
  final device = deviceName == null || deviceName.trim().isEmpty
      ? strings.remoteAccessErrorUnknownDevice
      : deviceName;
  return switch (code) {
    RemoteSourceError.serverUnavailable =>
      strings.remoteEgressServerUnavailable,
    RemoteSourceError.desktopBridgeUnavailable =>
      strings.remoteEgressDesktopBridgeUnavailable(device),
    RemoteSourceError.desktopJumpInBrowser => strings.desktopJumpNativeRequired,
    RemoteErrorCode.serverSourceUnconfirmed =>
      strings.remoteEgressServerUnconfirmed(
        hostName == null || hostName.trim().isEmpty ? '—' : hostName,
      ),
    RemoteErrorCode.remoteAccessOff => strings.remoteEgressTurnedOff(device),
    _ => remoteAccessErrorText(error, deviceName: deviceName, l10n: strings),
  };
}
