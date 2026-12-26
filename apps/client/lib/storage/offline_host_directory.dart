import 'dart:convert';

import '../domain/models.dart';

/// Display-only subset of the last unlocked Vault. This is deliberately not a
/// HostRecord: it cannot supply logins, SSH trust, routing or credentials.
typedef OfflineHost = ({
  String name,
  String address,
  int port,
  String protocol,
});

class OfflineHostDirectory {
  const OfflineHostDirectory(this.vaultName, this.hosts);

  final String vaultName;
  final List<OfflineHost> hosts;

  factory OfflineHostDirectory.capture(
    String vault,
    Iterable<HostRecord> hosts,
  ) => OfflineHostDirectory(vault, [
    for (final host in hosts)
      (
        name: host.name,
        address: host.address,
        port: host.port,
        protocol: host.protocol.name,
      ),
  ]);

  String encode() => jsonEncode({
    'vault': vaultName,
    'hosts': [
      for (final h in hosts) [h.name, h.address, h.port, h.protocol],
    ],
  });

  factory OfflineHostDirectory.decode(String data) {
    final json = jsonDecode(data) as Map<String, dynamic>;
    return OfflineHostDirectory(json['vault'] as String, [
      for (final row in json['hosts'] as List)
        (
          name: row[0] as String,
          address: row[1] as String,
          port: row[2] as int,
          protocol: row[3] as String,
        ),
    ]);
  }
}
