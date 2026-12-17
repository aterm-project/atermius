import 'package:aterm_client/domain/host_merge.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ssh = HostRecord(
    id: 'a',
    name: 'Box',
    address: '10.0.0.9',
    username: 'root',
    tags: ['lab'],
  );
  const rdp = HostRecord(
    id: 'b',
    name: 'Box RDP',
    address: '10.0.0.9',
    port: 3390,
    protocol: HostProtocol.rdp,
    username: 'Administrator',
    tags: ['Lab', 'win'],
    isFavorite: true,
    manifest: {'rdp_settings_v1': {'width': 1280}},
  );
  const ssh2 = HostRecord(
    id: 'c',
    name: 'Box deploy',
    address: '10.0.0.9',
    username: 'deploy',
  );
  const other = HostRecord(
    id: 'd',
    name: 'Other',
    address: '10.0.0.10',
    username: 'root',
    jumpHostId: 'b',
  );

  test('groups by address ignoring port', () {
    final groups = sameAddressHostGroups([ssh, rdp, ssh2, other]);
    expect(groups, hasLength(1));
    expect(groups.single.hosts.map((h) => h.id), ['a', 'b', 'c']);
    expect(groups.single.mergeable, isTrue);
  });

  test('absorbs disjoint protocols and keeps overlapping hosts', () {
    final plan = planHostMerge(ssh, [rdp, ssh2, other]);
    expect(plan.absorbed.map((h) => h.id), ['b']);
    expect(plan.skipped.map((h) => h.id), ['c', 'd']);
    final merged = plan.merged;
    expect(merged.id, 'a');
    expect(merged.protocols, [HostProtocol.ssh, HostProtocol.rdp]);
    expect(merged.forProtocol(HostProtocol.rdp).port, 3390);
    expect(merged.forProtocol(HostProtocol.rdp).username, 'Administrator');
    expect(merged.tags, ['lab', 'win']);
    expect(merged.isFavorite, isTrue);
    expect(merged.manifest?['rdp_settings_v1'], {'width': 1280});
    expect(merged.validate(), isNull);
    final repointed = repointJumpHosts([ssh, rdp, ssh2, other], {'b'}, 'a');
    expect(repointed.single.id, 'd');
    expect(repointed.single.jumpHostId, 'a');
  });
}
