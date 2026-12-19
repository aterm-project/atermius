// The host label of an inbound channel on the target (design §12, Active
// Remote Sessions: "host label resolved locally"). A requester is a device
// of the same account, so the Host it reaches through this device is
// normally saved in this device's Vault as well; its name is looked up here
// and never sent anywhere.
import '../../domain/models.dart';

/// The saved name of the Host an `egress.tcp` channel dials, from [hosts]
/// (this device's Vault), or null when none matches (quick connect, a local
/// profile, a Host of another Vault): the caller then shows `address:port`.
///
/// The address matches case-insensitively (IPv6 brackets ignored) and the
/// port exactly, when one is given, against any protocol the Host offers.
/// Hosts that offer the channel's [protocol] come before the others (a jump
/// host is dialled as SSH for a Telnet target). Several different names for
/// the same endpoint are listed, the first two in name order and then the
/// count of the rest.
String? remoteSavedHostLabel(
  Iterable<HostRecord> hosts, {
  required String address,
  int? port,
  String? protocol,
}) {
  final wanted = _bare(address);
  if (wanted.isEmpty) return null;
  final matches = [
    for (final host in hosts)
      if (_bare(host.address) == wanted &&
          (port == null ||
              host.endpoints.any((endpoint) => endpoint.port == port)) &&
          host.name.trim().isNotEmpty)
        host,
  ];
  if (matches.isEmpty) return null;
  final sameProtocol = [
    for (final host in matches)
      if (host.endpoints.any(
        (endpoint) =>
            endpoint.protocol.name == protocol &&
            (port == null || endpoint.port == port),
      ))
        host,
  ];
  final names = {
    for (final host in sameProtocol.isEmpty ? matches : sameProtocol)
      host.name.trim(),
  }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  if (names.length <= 2) return names.join(', ');
  return '${names.take(2).join(', ')} +${names.length - 2}';
}

String _bare(String address) {
  var value = address.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']')) {
    value = value.substring(1, value.length - 1);
  }
  return value;
}
