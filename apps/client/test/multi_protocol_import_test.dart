import 'package:aterm_client/domain/ansible_inventory_metadata.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/import/ansible_inventory_import.dart';
import 'package:aterm_client/import/ansible_inventory_refresh.dart';
import 'package:aterm_client/import/termius_csv.dart';
import 'package:aterm_client/import/termius_transfer.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_fixture.dart';

const _header = 'Groups,Label,Tags,Hostname/IP,Protocol,Port,Username,Password';
const _hostId = '22222222-2222-4222-8222-222222222222';
const _sourceId = '11111111-1111-4111-8111-111111111111';
const _revisionId = '55555555-5555-4555-8555-555555555555';

int _ids = 0;
String _id() =>
    '00000000-0000-4000-8000-${(++_ids).toString().padLeft(12, '0')}';

/// RDP by default, with SSH on 2222 and a saved password for each.
HostRecord _machine({String id = _hostId}) =>
    HostRecord(
          id: id,
          name: 'Workstation',
          address: '10.0.0.5',
          port: 2222,
          username: 'root',
          login: const HostLogin(
            kind: AuthKind.password,
            password: 'ssh-secret',
          ),
          revisionId: _revisionId,
        )
        .withEndpoint(
          const HostEndpoint(
            protocol: HostProtocol.rdp,
            username: 'Administrator',
            login: HostLogin(kind: AuthKind.password, password: 'rdp-secret'),
          ),
        )
        .withDefaultProtocol(HostProtocol.rdp);

void main() {
  useAppLocaleFixture('en');

  group('Termius import planning', () {
    test('a row equal to any protocol of a saved Host is that Host', () {
      final catalog = TermiusCatalog(hosts: [_machine()], groups: const []);
      final document = TermiusCsvImporter.parse(
        [
          _header,
          ',Workstation,,10.0.0.5,ssh,2222,root,',
          ',Workstation,,10.0.0.5,ssh,22,root,',
        ].join('\n'),
      );
      final plan = TermiusImportPlanner.plan(document, catalog, newId: _id);
      expect(plan.rows.map((r) => r.disposition).toList(), [
        TermiusRowDisposition.skippedExisting,
        TermiusRowDisposition.create,
      ]);
      // A separate source entry is never merged into the saved Host.
      expect(plan.hostsToCreate.single.isMultiProtocol, isFalse);
    });

    test('the catalog fingerprint follows every protocol', () {
      final machine = _machine();
      final changed = machine.withEndpoint(
        machine.endpointFor(HostProtocol.ssh)!.copyWith(port: 2200),
      );
      expect(
        TermiusCatalog(hosts: [machine], groups: const []).fingerprint,
        isNot(TermiusCatalog(hosts: [changed], groups: const []).fingerprint),
      );
    });
  });

  group('Termius export', () {
    test('CSV writes one row per protocol with its own sign-in', () {
      final catalog = TermiusCatalog(hosts: [_machine()], groups: const []);
      final all = TermiusExporter.csv(
        catalog,
        options: const TermiusExportOptions(
          includePasswords: true,
          includeRemoteDesktops: true,
        ),
      );
      final rows = TermiusCsv.parse(all.text).map((r) => r.fields).toList();
      expect(rows.skip(1).toList(), [
        ['', 'Workstation', '', '10.0.0.5', 'rdp', '3389', 'Administrator',
          'rdp-secret'],
        ['', 'Workstation', '', '10.0.0.5', 'ssh', '2222', 'root',
          'ssh-secret'],
      ]);
      expect(all.exportedHosts, 2);

      final sshOnly = TermiusExporter.csv(
        catalog,
        options: const TermiusExportOptions(includePasswords: true),
      );
      final sshRows = TermiusCsv.parse(sshOnly.text).map((r) => r.fields);
      expect(sshRows.skip(1).single, [
        '',
        'Workstation',
        '',
        '10.0.0.5',
        'ssh',
        '2222',
        'root',
        'ssh-secret',
      ]);
    });

    test('OpenSSH config uses the SSH endpoint of an RDP-default Host', () {
      final catalog = TermiusCatalog(
        hosts: [
          _machine(),
          const HostRecord(
            id: 'rdp-only',
            name: 'Desktop',
            address: '10.0.0.6',
            port: 3389,
            protocol: HostProtocol.rdp,
          ),
        ],
        groups: const [],
      );
      final result = TermiusExporter.openSsh(catalog);
      expect(result.exportedHosts, 1);
      expect(result.text, contains('Host Workstation\n'));
      expect(result.text, contains('    HostName 10.0.0.5\n'));
      expect(result.text, contains('    User root\n'));
      expect(result.text, contains('    Port 2222\n'));
      expect(result.text, isNot(contains('3389')));
      expect(
        result.issues.map((i) => i.code),
        contains(TermiusIssueCode.exportSkippedProtocol),
      );
    });
  });

  group('Ansible refresh', () {
    HostRecord imported(HostRecord host) => host.copyWithAnsibleInventoryImport(
      AnsibleInventoryImportMetadata(
        sourceId: _sourceId,
        sourceLabel: 'Inventory',
        entryKey: 'web-01',
        baseline: AnsibleInventoryImportedValues(
          name: 'Workstation',
          address: '10.0.0.5',
          port: 2222,
          username: 'root',
          tags: const [],
        ),
      ),
    );

    test('updates the SSH endpoint whatever the default is', () {
      final saved = imported(_machine());
      final parsed = AnsibleInventoryImporter.parse('''
[web]
web-01 ansible_host=10.0.0.5 ansible_user=deploy ansible_port=2200
''');
      final plan = planAnsibleInventoryRefresh(
        parsed: parsed,
        savedHosts: [saved],
        sourceId: _sourceId,
        sourceLabel: 'Inventory',
      );
      final row = plan.rows.single;
      expect(row.status, AnsibleInventoryRefreshStatus.update);
      expect(row.hasConflict, isFalse);
      final planned = row.plannedHost!;
      expect(planned.defaultProtocol, HostProtocol.rdp);
      final stored = HostRecord.fromJson(planned.toJson());
      expect(stored.defaultProtocol, HostProtocol.rdp);
      expect(stored.port, 3389);
      expect(stored.username, 'Administrator');
      final ssh = stored.forProtocol(HostProtocol.ssh);
      expect(ssh.port, 2200);
      expect(ssh.username, 'deploy');
      expect(ssh.login?.password, 'ssh-secret');
      expect(
        stored.forProtocol(HostProtocol.rdp).login?.password,
        'rdp-secret',
      );
    });

    test('a Host that no longer offers SSH is left alone', () {
      final saved = imported(_machine()).withoutProtocol(HostProtocol.ssh);
      final parsed = AnsibleInventoryImporter.parse('''
[web]
web-01 ansible_host=10.0.0.5 ansible_user=deploy
''');
      final plan = planAnsibleInventoryRefresh(
        parsed: parsed,
        savedHosts: [saved],
        sourceId: _sourceId,
        sourceLabel: 'Inventory',
      );
      final row = plan.rows.single;
      expect(row.status, AnsibleInventoryRefreshStatus.skipped);
      expect(row.needsSave, isFalse);
      expect(row.note, currentL10n.mpSyncInventoryNoSsh);
    });
  });
}
