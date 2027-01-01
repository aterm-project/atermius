// Remote Access names a session's protocol with [RemoteSessionProtocol]; a
// saved Host with [HostProtocol]. A multi-protocol Host (one machine with
// SSH, RDP, VNC and Telnet endpoints) is shown, opened and re-read as its
// view for the protocol a session uses, so the two have to be mapped.
import '../../domain/models.dart';
import '../contracts.dart';

/// The Host protocol of a session of [protocol], or null for a Console or
/// serial session (no saved Host).
HostProtocol? hostProtocolOfRemoteSession(RemoteSessionProtocol protocol) =>
    switch (protocol) {
      RemoteSessionProtocol.ssh => HostProtocol.ssh,
      RemoteSessionProtocol.telnet => HostProtocol.telnet,
      RemoteSessionProtocol.rdp => HostProtocol.rdp,
      RemoteSessionProtocol.vnc => HostProtocol.vnc,
      RemoteSessionProtocol.adb => HostProtocol.adb,
      RemoteSessionProtocol.console || RemoteSessionProtocol.serial => null,
    };

/// The session protocol a connection to a Host with [protocol] reports.
RemoteSessionProtocol remoteSessionProtocolOfHost(HostProtocol protocol) =>
    switch (protocol) {
      HostProtocol.ssh => RemoteSessionProtocol.ssh,
      HostProtocol.telnet => RemoteSessionProtocol.telnet,
      HostProtocol.rdp => RemoteSessionProtocol.rdp,
      HostProtocol.vnc => RemoteSessionProtocol.vnc,
      HostProtocol.adb => RemoteSessionProtocol.adb,
    };

/// [host] as its view for the protocol of a session of [protocol]: null when
/// the session has no Host protocol or [host] does not offer it.
HostRecord? hostViewForRemoteSession(
  HostRecord? host,
  RemoteSessionProtocol protocol,
) {
  final wanted = hostProtocolOfRemoteSession(protocol);
  return wanted == null ? null : host?.tryForProtocol(wanted);
}
