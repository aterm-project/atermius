import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/records/host_record_writer.dart';
import 'package:aterm_client/records/reference_writer.dart';
import 'package:flutter_test/flutter_test.dart';

const host = HostRecord(
  id: 'h',
  name: 'Build',
  address: 'build.example',
  username: 'ops',
  otherEndpoints: [HostEndpoint(protocol: HostProtocol.rdp, credentialId: 'c')],
);
const credential = CredentialRecord(
  id: 'c',
  name: 'Login',
  username: 'ops',
  secret: 'value',
);
const group = GroupRecord(id: 'g', name: 'Servers');
const snippet = SnippetRecord(
  id: 's',
  title: 'Inspect',
  body: 'echo ok',
  parameters: [SnippetParameter.credential(name: 'token', credentialId: 'c')],
);

void main() {
  test('only the authenticated header can supply the editor base revision', () {
    final row = <String, dynamic>{
      ...host.toJson(),
      '_record_id': 'h',
      '_revision_id': 'r2',
      'revision_id': 'stale',
    };
    expect(HostRecordWriter.authenticatedHead('h', row).revisionId, 'r2');
    for (final invalid in [
      null,
      {...row, '_record_id': 'other'},
      {...row, 'id': 'other'},
      {...row, 'type': 'group'},
      {...row, '_revision_id': ''},
    ]) {
      expect(
        () => HostRecordWriter.authenticatedHead('h', invalid),
        throwsFormatException,
      );
    }
  });

  test(
    'a field rebase keeps sibling edits and detects same-field conflicts',
    () {
      final edit = HostEdit(
        original: host,
        edited: host.copyWith(name: 'Renamed'),
      );
      final latest = host.copyWith(isFavorite: true);
      final merged = edit.rebase(latest)!;
      expect(merged.name, 'Renamed');
      expect(merged.isFavorite, isTrue);
      expect(HostRecordWriter.changesReferences(latest, merged), isFalse);
      expect(
        () => edit.rebase(host.copyWith(name: 'Elsewhere')),
        throwsFormatException,
      );
    },
  );

  test(
    'all protocol credentials, group and jump edges require catalog CAS',
    () {
      for (final candidate in [
        host.copyWith(groupId: 'g'),
        host.copyWith(jumpHostId: 'j'),
        host.copyWith(
          otherEndpoints: const [
            HostEndpoint(protocol: HostProtocol.rdp, credentialId: 'other'),
          ],
        ),
      ]) {
        expect(HostRecordWriter.changesReferences(host, candidate), isTrue);
      }
    },
  );

  test(
    'restore detects attachment changes after probing object availability',
    () {
      final edit = HostEdit.restore(
        original: host,
        edited: host.copyWith(
          manifest: const {
            'object_refs': ['old'],
          },
        ),
        restoreAttachments: true,
      );
      expect(
        () => edit.rebase(
          host.copyWith(
            manifest: const {
              'object_refs': ['other'],
            },
          ),
        ),
        throwsFormatException,
      );
      expect(edit.rebase(host)?.manifest?['object_refs'], ['old']);
    },
  );

  test(
    'rollback and deletion guard secondary protocol and snippet references',
    () {
      for (final inSnippet in [true, false]) {
        final ReferenceCatalog catalog = (
          credentialsById: {'c': credential},
          hosts: inSnippet ? [] : [host],
          groups: [],
          snippets: inSnippet ? [snippet] : [],
        );
        expect(
          () => ReferenceWriter.checkCredentialDeletion('c', catalog),
          throwsFormatException,
        );
        expect(
          ReferenceWriter.referencedAfterCreate(
            'c',
            RecordKind.credential,
            catalog,
          ),
          isTrue,
        );
      }
    },
  );

  test('child links and jump targets block compensating deletion', () {
    const ReferenceCatalog catalog = (
      credentialsById: {},
      hosts: [
        HostRecord(
          id: 'hop',
          name: 'Hop',
          address: 'hop.example',
          jumpHostId: 'h',
        ),
      ],
      groups: [
        group,
        GroupRecord(id: 'sub', name: 'Child', parentId: 'g'),
      ],
      snippets: [],
    );
    expect(
      () => ReferenceWriter.checkGroupDeletion('g', catalog),
      throwsFormatException,
    );
    expect(
      ReferenceWriter.referencedAfterCreate('g', RecordKind.group, catalog),
      isTrue,
    );
    expect(
      ReferenceWriter.referencedAfterCreate('h', RecordKind.host, catalog),
      isTrue,
    );
    expect(
      ReferenceWriter.referencedAfterCreate('sub', RecordKind.group, catalog),
      isFalse,
    );
  });

  test(
    'group normalization retains opaque fields and credential references',
    () {
      const original = GroupRecord(
        id: 'g',
        name: '  Root  ',
        defaultCredentialId: 'c',
        manifest: {'custom': true},
        color: 42,
      );
      final saved = ReferenceWriter.normalizeGroup(original);
      expect(saved.toJson(), {...original.toJson(), 'name': 'Root'});
    },
  );

  test('a private key credential cannot use the password as a key', () {
    expect(
      () => ReferenceWriter.validateCredential(
        const CredentialRecord(
          id: 'c',
          name: 'Login',
          username: 'ops',
          kind: AuthKind.privateKey,
          secret: 'value',
        ),
      ),
      throwsFormatException,
    );
  });
}
