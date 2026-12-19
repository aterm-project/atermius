import '../domain/host_merge.dart';
import '../domain/models.dart';
import 'local_host_repository.dart';

/// [target] with the protocols of [draft] (a new Host from the editor, at
/// the same address) that [target] does not offer yet: their endpoints and
/// protocol settings join [target], whose own endpoints, name, group, Jump
/// Host and default protocol stay as they are (see [planHostMerge]).
///
/// Null when [draft] adds no protocol to [target] or is at another address.
HostRecord? localHostWithAddedProtocols(HostRecord target, HostRecord draft) {
  var addition = draft.canonical;
  for (final protocol in draft.protocols) {
    if (!target.supports(protocol)) continue;
    // Every protocol of the draft is offered already.
    if (!addition.isMultiProtocol) return null;
    addition = addition.withoutProtocol(protocol);
  }
  final plan = planHostMerge(target.canonical, [addition]);
  return plan.canMerge ? plan.merged : null;
}

/// Stores a confirmed merge in a local profile through [repository]'s
/// revision-checked writes: the merged Host first, then every Host of
/// [hosts] that jumped through a merged-away Host, pointed at the merged one,
/// then the merged-away Hosts are deleted. Nothing is lost when a later step
/// fails: the merged Host already offers every protocol of the Hosts that
/// are still there. Returns the merged Host as saved.
Future<HostRecord> storeLocalHostMerge(
  LocalHostRepository repository,
  HostMergePlan plan, {
  required Iterable<HostRecord> hosts,
}) async {
  var merged = plan.merged.canonical;
  final baseRevision = merged.revisionId;
  if (!plan.canMerge || baseRevision == null) {
    throw StateError('Nothing to merge.');
  }
  final absorbedIds = {for (final host in plan.absorbed) host.id};
  final repointed = repointJumpHosts(
    [
      merged,
      for (final host in hosts)
        if (host.id != merged.id) host,
    ],
    absorbedIds,
    merged.id,
  );
  // The merged Host never jumps through a Host merged into it.
  for (final host in repointed) {
    if (host.id == merged.id) merged = host;
  }
  final saved = await repository.updateHost(
    host: merged,
    baseRevisionId: baseRevision,
  );
  for (final host in repointed) {
    if (host.id == merged.id) continue;
    final revision = host.revisionId;
    if (revision == null) throw StateError('A Host has no revision.');
    await repository.updateHost(host: host, baseRevisionId: revision);
  }
  for (final host in plan.absorbed) {
    final revision = host.revisionId;
    if (revision == null) throw StateError('A Host has no revision.');
    await repository.deleteHost(recordId: host.id, baseRevisionId: revision);
  }
  return saved;
}
