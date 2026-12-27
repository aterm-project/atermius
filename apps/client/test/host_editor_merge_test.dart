import 'package:aterm_client/cloud/host_editor_merge.dart';
import 'package:aterm_client/cloud/vault_reference_catalog.dart';
import 'package:aterm_client/domain/host_credential.dart';
import 'package:aterm_client/domain/host_references.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ssh = HostRecord(
    id: 'host',
    name: 'Server',
    address: 'host.example.test',
    revisionId: 'old',
    color: 1,
    otherEndpoints: [HostEndpoint(protocol: HostProtocol.rdp)],
  );

  test('editor merges endpoint intent with a later transport observation', () {
    final latest = ssh.copyWith(
      name: 'Renamed',
      color: 2,
      revisionId: 'new',
      manifest: {'observation': 'preserve'},
    );
    final result = mergeHostEditorChanges(
      original: ssh,
      edited: ssh.copyWith(
        color: 3,
        otherEndpoints: [
          const HostEndpoint(protocol: HostProtocol.rdp, port: 3391),
        ],
      ),
      latest: latest,
    );
    expect(result.name, 'Renamed');
    expect(result.color, 2);
    expect(result.revisionId, 'new');
    expect(result.endpointFor(HostProtocol.rdp)?.port, 3391);
    expect(result.manifest?['observation'], 'preserve');
    expect(sameEndpointCredentials(result, latest), isTrue);
    expect(ssh.endpointFor(HostProtocol.rdp)?.port, 3389);
  });

  test(
    'restore owns color and rejects a collision instead of overwriting it',
    () {
      final edited = ssh.copyWith(color: 2);
      expect(
        mergeHostEditorChanges(
          original: ssh,
          edited: edited,
          latest: ssh,
          restoreVersion: true,
        ).color,
        2,
      );
      expect(
        () => mergeHostEditorChanges(
          original: ssh,
          edited: edited,
          latest: ssh.copyWith(color: 3),
          restoreVersion: true,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'only routes crossing the edited host block an otherwise valid save',
    () {
      const child = HostRecord(
        id: 'child',
        name: 'Child',
        address: 'child.example.test',
        jumpHostId: 'host',
      );
      const broken = HostRecord(
        id: 'broken',
        name: 'Broken',
        address: 'missing.example.test',
        jumpHostId: 'gone',
      );
      String? check(HostRecord edited) => validateHost(
        edited,
        hosts: const [ssh, child, broken],
        groups: const [],
        credentials: const [],
      );
      expect(check(ssh), isNull);
      expect(check(ssh.copyWith(jumpHostId: 'child')), isNotNull);
      expect(
        check(
          ssh.copyWith(
            otherEndpoints: [
              const HostEndpoint(
                protocol: HostProtocol.rdp,
                credentialId: 'missing',
              ),
            ],
          ),
        ),
        isNotNull,
      );
    },
  );

  test('a broken group default never falls through to another credential', () {
    final result = resolveCredentialReference(
      hostCredentialId: null,
      groupId: 'child',
      groups: const [
        GroupRecord(
          id: 'child',
          name: 'Child',
          parentId: 'parent',
          defaultCredentialId: 'gone',
        ),
        GroupRecord(
          id: 'parent',
          name: 'Parent',
          defaultCredentialId: 'available',
        ),
      ],
      credentials: const [
        CredentialRecord(
          id: 'available',
          name: 'Other',
          username: 'user',
          secret: 'fixture',
        ),
      ],
    );
    expect(result.sourceGroupId, 'child');
    expect(result.hasStaleReference, isTrue);
    expect(result.credential, isNull);
  });

  test('deletion catalog rejects ambiguous and unknown record identities', () {
    for (final row in [
      {'id': 'a', '_record_id': 'b', 'type': 'host'},
      {'id': 'a', 'type': 'unknown'},
    ]) {
      expect(() => credentialReferenceCatalog([row]), throwsFormatException);
    }
  });
}
