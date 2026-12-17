import 'models.dart';

/// Saved Hosts that are the same machine: equal [hostAddressIdentity],
/// ports ignored. Only groups of two or more are reported.
class SameAddressHostGroup {
  const SameAddressHostGroup(this.address, this.hosts);

  /// The normalized address (see [hostAddressIdentity]).
  final String address;

  /// In the order they were given.
  final List<HostRecord> hosts;

  /// True when at least two of the Hosts offer different protocols and could
  /// become one multi-protocol Host.
  bool get mergeable => planHostMerge(hosts.first, hosts.skip(1)).canMerge;
}

List<SameAddressHostGroup> sameAddressHostGroups(Iterable<HostRecord> hosts) {
  final byAddress = <String, List<HostRecord>>{};
  for (final host in hosts) {
    final key = hostAddressIdentity(host.address);
    if (key.isEmpty) continue;
    byAddress.putIfAbsent(key, () => []).add(host.canonical);
  }
  return [
    for (final entry in byAddress.entries)
      if (entry.value.length > 1)
        SameAddressHostGroup(entry.key, List.unmodifiable(entry.value)),
  ];
}

/// The saved Hosts with the same address as [address], ports ignored.
List<HostRecord> hostsAtAddress(Iterable<HostRecord> hosts, String address) {
  final key = hostAddressIdentity(address);
  if (key.isEmpty) return const [];
  return [
    for (final host in hosts)
      if (hostAddressIdentity(host.address) == key) host.canonical,
  ];
}

/// What [planHostMerge] would do.
class HostMergePlan {
  const HostMergePlan({
    required this.merged,
    required this.absorbed,
    required this.skipped,
  });

  /// The target Host with the absorbed Hosts' protocols added. Same id as
  /// the target; save it.
  final HostRecord merged;

  /// Hosts whose every protocol moved into [merged]; delete them (they go to
  /// the recycle bin) after saving [merged].
  final List<HostRecord> absorbed;

  /// Hosts left as they are: a different address, or a protocol [merged]
  /// already offers (two SSH logins to one machine stay two Hosts).
  final List<HostRecord> skipped;

  bool get canMerge => absorbed.isNotEmpty;
}

/// Manifest entries that describe how one protocol connects; they move with
/// that protocol when the target does not already have them.
const _protocolManifestKeys = {
  HostProtocol.rdp: ['rdp_settings_v1'],
  HostProtocol.vnc: ['vnc_settings_v1'],
  HostProtocol.ssh: ['ssh_legacy_algorithms'],
};

/// Merges [others] into [target] without losing a login: each other Host
/// that has the same address and none of the protocols already gathered is
/// absorbed whole (all its endpoints, its protocol settings, its tags and
/// favourite flag). The target keeps its own name, group, colour, Jump Host,
/// connection source and default protocol.
HostMergePlan planHostMerge(HostRecord target, Iterable<HostRecord> others) {
  var merged = target.canonical;
  final absorbed = <HostRecord>[];
  final skipped = <HostRecord>[];
  for (final raw in others) {
    final other = raw.canonical;
    if (other.id == merged.id) continue;
    if (!merged.sameAddressAs(other) ||
        other.protocols.any(merged.supports) ||
        merged.protocols.length + other.protocols.length >
            HostProtocol.values.length) {
      skipped.add(other);
      continue;
    }
    for (final endpoint in other.endpoints) {
      merged = merged.withEndpoint(endpoint);
    }
    final manifest = {...?merged.manifest};
    for (final protocol in other.protocols) {
      for (final key in _protocolManifestKeys[protocol] ?? const <String>[]) {
        final value = other.manifest?[key];
        if (value != null && !manifest.containsKey(key)) manifest[key] = value;
      }
    }
    final tags = [...merged.tags];
    for (final tag in other.tags) {
      if (!tags.any((t) => t.toLowerCase() == tag.toLowerCase())) {
        tags.add(tag);
      }
    }
    merged = merged.copyWith(
      tags: tags,
      isFavorite: merged.isFavorite || other.isFavorite,
      manifest: manifest.isEmpty ? null : manifest,
      clearManifest: manifest.isEmpty,
    );
    absorbed.add(other);
  }
  return HostMergePlan(
    merged: merged,
    absorbed: List.unmodifiable(absorbed),
    skipped: List.unmodifiable(skipped),
  );
}

/// Hosts in [all] whose Jump Host is one of [absorbedIds], pointed at
/// [mergedId] instead. Save them together with a merge so no route breaks
/// when the absorbed Hosts are deleted. The merged Host itself never jumps
/// through itself: its own reference is cleared when it would.
List<HostRecord> repointJumpHosts(
  Iterable<HostRecord> all,
  Set<String> absorbedIds,
  String mergedId,
) => [
  for (final host in all)
    if (!absorbedIds.contains(host.id) &&
        host.jumpHostId != null &&
        absorbedIds.contains(host.jumpHostId))
      host.id == mergedId
          ? host.canonical.copyWith(clearJumpHost: true)
          : host.canonical.copyWith(jumpHostId: mergedId),
];
