import 'dart:convert';

import 'package:cryptography/cryptography.dart' as cryptography;

import '../crypto/jcs.dart';
import '../domain/host_credential.dart';
import '../domain/host_references.dart' as host_graph;
import '../domain/models.dart';
import '../l10n/l10n.dart';

typedef ResolvedSshHop = ({HostRecord host, CredentialRecord credential});

Future<String> fingerprintSshCredential(CredentialRecord credential) async {
  final digest = await cryptography.Sha256().hash(
    utf8.encode(canonicalJson(credential.toJson())),
  );
  return base64Url.encode(digest.bytes);
}

/// Resolves from the current directory, including per-protocol embedded
/// logins. A temporary jump replaces only the target's first reference.
class SshRouteResolver {
  const SshRouteResolver({
    required this.hosts,
    required this.resolveCredential,
    required this.savedHost,
    required this.vaultId,
  });

  final Iterable<HostRecord> Function() hosts;
  final HostCredentialResolution Function(HostRecord) resolveCredential;
  final HostRecord? Function(HostRecord) savedHost;
  final String? Function() vaultId;

  List<ResolvedSshHop> jumps(HostRecord host, {String? temporaryJumpHostId}) {
    if (temporaryJumpHostId != null) {
      host = host.copyWith(jumpHostId: temporaryJumpHostId);
    }
    final byId = {
      for (final candidate in hosts()) candidate.id: candidate,
      host.id: host,
    };
    final issue = host_graph.jumpHostIssue(host, byId);
    if (issue != null) throw StateError(issue);
    final hops = <ResolvedSshHop>[];
    var next = host.jumpHostId;
    while (next != null) {
      final jump = byId[next]!.forProtocol(HostProtocol.ssh);
      final resolution = resolveCredential(jump);
      final credential = resolution.credential;
      if (credential == null) {
        throw StateError(
          currentL10n.couldntResolveTheSshCredentialFor(
            jump.name,
            resolution.connectionError,
          ),
        );
      }
      hops.add((host: jump, credential: credential));
      next = jump.jumpHostId;
    }
    return hops.reversed.toList(growable: false);
  }

  /// Synchronous so an invalid route cannot leave a new pending tab behind.
  SshRoute resolve(HostRecord host, {String? temporaryJumpHostId}) {
    final resolution = resolveCredential(host);
    final credential = resolution.credential;
    if (credential == null) throw StateError(resolution.connectionError);
    return SshRoute._(
      (host: host, credential: credential),
      jumps(host, temporaryJumpHostId: temporaryJumpHostId),
      temporaryJumpHostId,
    );
  }

  /// Re-resolve after the last asynchronous fingerprint. Only host snapshots
  /// and hashes are retained by the caller for forwarding and binding checks.
  Future<Map<String, String>> prepare(
    SshRoute route, {
    String? expectedVaultId,
  }) async {
    final fingerprints = <String, String>{
      for (final hop in route._all)
        hop.host.id: await fingerprintSshCredential(hop.credential),
    };
    final target = route.target.host;
    final current = savedHost(target);
    if (expectedVaultId != null && vaultId() != expectedVaultId) {
      throw StateError(currentL10n.theVaultWasSwitchedWhilePreparing);
    }
    if (expectedVaultId != null && current == null) {
      throw StateError(currentL10n.theWorkspaceHostWasRemovedFrom);
    }
    if (current != null &&
        canonicalJson(current.toJson()) != route.hostSnapshots[target.id]) {
      throw StateError(currentL10n.theHostOrJumpHostRoute);
    }
    final credential = resolveCredential(current ?? target).credential;
    if (credential == null ||
        canonicalJson(credential.toJson()) != route._credentials[target.id]) {
      throw StateError(currentL10n.theTargetHostsSshCredentialChanged);
    }
    final latest = jumps(
      current ?? target,
      temporaryJumpHostId: route.temporaryJumpHostId,
    );
    if (latest.length != route.jumps.length) {
      throw StateError(currentL10n.theJumpHostRouteChangedWhile);
    }
    for (final (index, hop) in latest.indexed) {
      final id = route.jumps[index].host.id;
      if (hop.host.id != id ||
          canonicalJson(hop.host.toJson()) != route.hostSnapshots[id] ||
          canonicalJson(hop.credential.toJson()) != route._credentials[id] ||
          !fingerprints.containsKey(id)) {
        throw StateError(currentL10n.theJumpHostRouteOrCredential);
      }
    }
    return fingerprints;
  }
}

class SshRoute {
  SshRoute._(this.target, List<ResolvedSshHop> jumps, this.temporaryJumpHostId)
    : jumps = List.unmodifiable(jumps) {
    hostSnapshots = Map.unmodifiable({
      for (final hop in _all) hop.host.id: canonicalJson(hop.host.toJson()),
    });
    _credentials = {
      for (final hop in _all)
        hop.host.id: canonicalJson(hop.credential.toJson()),
    };
  }

  final ResolvedSshHop target;
  final List<ResolvedSshHop> jumps;
  final String? temporaryJumpHostId;
  late final Map<String, String> hostSnapshots;
  late final Map<String, String> _credentials;
  Iterable<ResolvedSshHop> get _all => [target, ...jumps];
}
