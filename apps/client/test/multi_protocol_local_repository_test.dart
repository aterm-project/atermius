import 'dart:io';

import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/import/termius_transfer.dart';
import 'package:aterm_client/import/termius_seed_sync_io.dart';
import 'package:aterm_client/storage/local_host_repository.dart';
import 'package:aterm_client/storage/local_profile_catalog.dart';
import 'package:aterm_client/storage/local_profile_service.dart';
import 'package:aterm_client/storage/local_vault_database.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

const _machineId = '11111111-1111-4111-8111-111111111111';
const _rdpOnlyId = '22222222-2222-4222-8222-222222222222';
const _targetId = '33333333-3333-4333-8333-333333333333';
const _credentialId = '44444444-4444-4444-8444-444444444444';
const _missingId = '55555555-5555-4555-8555-555555555555';
const _revisionId = '66666666-6666-4666-8666-666666666666';

/// RDP by default, SSH as its other protocol.
HostRecord _machine({String? sshCredentialId}) =>
    HostRecord(
          id: 'draft',
          name: 'Workstation',
          address: '10.0.0.5',
          username: 'root',
          credentialId: sshCredentialId,
          authKind: sshCredentialId == null
              ? AuthKind.password
              : AuthKind.privateKey,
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
  late Directory directory;
  late LocalProfileCatalog catalog;
  late LocalProfileService service;
  late VaultCrypto crypto;
  final profiles = <UnlockedLocalProfile>[];
  final databases = <LocalVaultDatabase>[];

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    crypto = VaultCrypto(await SodiumSumoInit.init());
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('atermius-mp-local-');
    catalog = LocalProfileCatalog.forTesting(
      NativeDatabase(File('${directory.path}/catalog.sqlite')),
    );
    service = LocalProfileService(catalog: catalog, crypto: crypto);
    profiles.clear();
    databases.clear();
  });

  tearDown(() async {
    for (final database in databases.reversed) {
      await database.close();
    }
    for (final profile in profiles) {
      await profile.lock();
    }
    await catalog.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Future<LocalHostRepository> repository(String file) async {
    final profile = await service.create(
      password: 'correct horse battery staple',
    );
    profiles.add(profile);
    final record = profile.record;
    final database = await LocalVaultDatabase.openForTesting(
      executor: NativeDatabase(File('${directory.path}/$file')),
      profileId: record.profileId,
      localDataDomainId: record.localDataDomainId,
      localVaultId: record.localVaultId,
    );
    databases.add(database);
    return LocalHostRepository(
      database: database,
      profile: profile,
      crypto: crypto,
    );
  }

  test('a multi-protocol Host is stored and read back with its endpoints',
      () async {
    final repo = await repository('a.sqlite');
    final saved = await repo.createHost(_machine(), recordId: _machineId);
    final read = (await repo.getHost(_machineId))!;
    expect(read.defaultProtocol, HostProtocol.rdp);
    expect(read.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
    expect(read.login?.password, 'rdp-secret');
    expect(read.forProtocol(HostProtocol.ssh).username, 'root');
    expect(read.toJson(), _machine().toJson()..['id'] = _machineId);

    // Saving an SSH view stores the whole Host with its default unchanged.
    final view = read.forProtocol(HostProtocol.ssh).copyWith(port: 2222);
    final updated = await repo.updateHost(
      host: view,
      baseRevisionId: saved.revisionId!,
    );
    final again = (await repo.getHost(_machineId))!;
    expect(updated.id, _machineId);
    expect(again.defaultProtocol, HostProtocol.rdp);
    expect(again.port, 3389);
    expect(again.forProtocol(HostProtocol.ssh).port, 2222);
  });

  test('a Host whose default is RDP is a Jump Host through its SSH endpoint',
      () async {
    final repo = await repository('b.sqlite');
    final machine = await repo.createHost(_machine(), recordId: _machineId);
    await repo.createHost(
      const HostRecord(
        id: 'draft',
        name: 'Desktop',
        address: '10.0.0.6',
        port: 3389,
        protocol: HostProtocol.rdp,
      ),
      recordId: _rdpOnlyId,
    );
    final target = await repo.createHost(
      const HostRecord(
        id: 'draft',
        name: 'Target',
        address: '10.0.0.7',
        username: 'deploy',
        jumpHostId: _machineId,
      ),
      recordId: _targetId,
    );
    expect(target.jumpHostId, _machineId);

    // An RDP-only Host still cannot be one.
    await expectLater(
      repo.updateHost(
        host: target.copyWith(jumpHostId: _rdpOnlyId),
        baseRevisionId: target.revisionId!,
      ),
      throwsA(isA<FormatException>()),
    );
    // Nor can the Jump Host drop SSH while it is used as one.
    await expectLater(
      repo.updateHost(
        host: machine.withoutProtocol(HostProtocol.ssh),
        baseRevisionId: machine.revisionId!,
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('an endpoint Credential is checked and counted as a reference',
      () async {
    final repo = await repository('c.sqlite');
    final credential = await repo.createCredential(
      const CredentialRecord(
        id: _credentialId,
        name: 'Deploy key',
        username: 'root',
        kind: AuthKind.privateKey,
        privateKey:
            '-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n',
      ),
    );
    await expectLater(
      repo.createHost(
        _machine(sshCredentialId: _missingId),
        recordId: _machineId,
      ),
      throwsA(isA<FormatException>()),
    );
    final host = await repo.createHost(
      _machine(sshCredentialId: _credentialId),
      recordId: _machineId,
    );
    expect(host.forProtocol(HostProtocol.ssh).credentialId, _credentialId);
    await expectLater(
      repo.deleteCredential(
        recordId: _credentialId,
        baseRevisionId: credential.revisionId!,
      ),
      throwsA(
        isA<LocalCredentialInUseException>().having(
          (error) => error.hostId,
          'hostId',
          _machineId,
        ),
      ),
    );
  });

  test('archive import accepts endpoints and rejects malformed ones', () async {
    final source = await repository('d.sqlite');
    await source.createHost(_machine(), recordId: _machineId);
    final archive = await source.exportArchiveSnapshot();
    final hostRecord = archive.singleWhere((r) => r.recordId == _machineId);

    Future<void> importWith(
      String file,
      Map<String, Object?> Function(Map<String, Object?>) edit,
    ) async {
      final target = await repository(file);
      final plaintext = edit(
        Map<String, Object?>.from(hostRecord.plaintext)
          ..['endpoints'] = [
            for (final entry in hostRecord.plaintext['endpoints']! as List)
              Map<String, Object?>.from(entry as Map),
          ],
      );
      await target.importArchiveSnapshot([
        LocalProfileArchiveRecord(
          recordId: hostRecord.recordId,
          sourceRevisionId: hostRecord.sourceRevisionId,
          baseRevisionId: hostRecord.baseRevisionId,
          updatedAtMs: hostRecord.updatedAtMs,
          isDeleted: false,
          plaintext: plaintext,
        ),
      ]);
    }

    Map<String, Object?> Function(Map<String, Object?>) endpoint(
      void Function(Map<String, Object?> entry) change,
    ) => (json) {
      change((json['endpoints']! as List).single as Map<String, Object?>);
      return json;
    };

    await importWith('ok.sqlite', (json) => json);

    final rejected = <String, Map<String, Object?> Function(Map<String, Object?>)>{
      'unknown key': endpoint((e) => e['name'] = 'x'),
      'missing port': endpoint((e) => e.remove('port')),
      'non-canonical credential': endpoint(
        (e) => e
          ..['credential_id'] = 'not-a-uuid'
          ..['auth_kind'] = 'privateKey',
      ),
      'upper-case credential': endpoint(
        (e) => e
          ..['credential_id'] = _missingId.toUpperCase()
          ..['auth_kind'] = 'privateKey',
      ),
      'control character': endpoint((e) => e['username'] = 'ro\u0007ot'),
      'empty SSH user name': endpoint((e) => e['username'] = ''),
      'repeats the default': endpoint((e) => e['protocol'] = 'rdp'),
      'bad port': endpoint((e) => e['port'] = 70000),
      'not a list': (json) => json..['endpoints'] = {'protocol': 'ssh'},
      'repeated protocol': (json) => json
        ..['endpoints'] = [
          ...(json['endpoints']! as List),
          ...(json['endpoints']! as List),
        ],
    };
    var index = 0;
    for (final entry in rejected.entries) {
      await expectLater(
        importWith('bad${index++}.sqlite', entry.value),
        throwsA(isA<FormatException>()),
        reason: entry.key,
      );
    }
  });

  test('iCloud merge drops a missing endpoint Credential and keeps a jump '
      'through an SSH endpoint', () async {
    final repo = await repository('e.sqlite');
    final machine = _machine(
      sshCredentialId: _missingId,
    ).toJson()..['id'] = _machineId;
    final target = const HostRecord(
      id: _targetId,
      name: 'Target',
      address: '10.0.0.7',
      username: 'deploy',
      jumpHostId: _machineId,
    ).toJson();
    await repo.applyICloudRemoteBatch(
      records: [
        for (final json in [machine, target])
          LocalProfileArchiveRecord(
            recordId: json['id']! as String,
            sourceRevisionId: _revisionId,
            baseRevisionId: null,
            updatedAtMs: 1000,
            isDeleted: false,
            plaintext: json,
          ),
      ],
    );
    final storedMachine = (await repo.getHost(_machineId))!;
    expect(storedMachine.forProtocol(HostProtocol.ssh).credentialId, isNull);
    expect(storedMachine.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
    expect((await repo.getHost(_targetId))!.jumpHostId, _machineId);
  });

  test('a Termius seed updates each protocol of one Host in place', () async {
    final repo = await repository('f.sqlite');
    await repo.createHost(_machine(), recordId: _machineId);
    final document = TermiusCsvImporter.parse(
      [
        'Groups,Label,Tags,Hostname/IP,Protocol,Port,Username,Password',
        ',Workstation,,10.0.0.5,ssh,22,root,ssh-new',
        ',Workstation,,10.0.0.5,rdp,3389,Administrator,rdp-new',
        ',Workstation,,10.0.0.5,vnc,5900,,vnc-new',
      ].join('\n'),
    );
    final report = await upsertTermiusDocumentToLocalRepository(
      repo,
      document,
    );
    expect(report.updatedHosts, 2);
    // A separate source entry is never merged into the saved Host.
    expect(report.createdHosts, 1);
    final hosts = await repo.listHosts();
    expect(hosts, hasLength(2));
    final machine = (await repo.getHost(_machineId))!;
    expect(machine.defaultProtocol, HostProtocol.rdp);
    expect(machine.protocols, [HostProtocol.rdp, HostProtocol.ssh]);
    expect(machine.login?.password, 'rdp-new');
    expect(
      machine.forProtocol(HostProtocol.ssh).login?.password,
      'ssh-new',
    );
    final vnc = hosts.singleWhere((h) => h.id != _machineId);
    expect(vnc.protocol, HostProtocol.vnc);
    expect(vnc.isMultiProtocol, isFalse);
  });
}
