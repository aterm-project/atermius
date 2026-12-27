import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/archive/portable_vault_archive.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/connection_source.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/sync/sync_repository.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sodium/sodium_sumo.dart';

const _space = '11111111-1111-4111-8111-111111111111';
const _instance = '22222222-2222-4222-8222-222222222222';
const _a = '33333333-3333-4333-8333-333333333333';
const _b = '44444444-4444-4444-8444-444444444444';
const _group = GroupRecord(
  id: '55555555-5555-4555-8555-555555555555',
  name: 'Only in A',
);

VaultDescriptor _vault(String id) => VaultDescriptor(
  id: id,
  role: 'owner',
  activeKeyEpoch: '1',
  membershipVersion: '1',
  canWrite: true,
);

class _NoNetwork extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      fail('No transport can be used outside the original workspace');
}

class _Controller extends AppController {
  _Controller({
    required super.sodium,
    required super.database,
    required super.secureStore,
    required super.repositoryForTesting,
    super.mobilePushAutoSyncForTesting,
  });
  Future<void> blockWrites(Completer<void> entered, Completer<void> release) =>
      serializeGroupMutation(() {
        entered.complete();
        return release.future;
      });

  @override
  Future<void> openTerminalTab(
    HostRecord host, {
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  }) async {
    expect(remoteSpawn, isFalse);
    expect(host.protocol, HostProtocol.ssh);
    throw StateError('policy refused this connection');
  }
}

class _BlockedArchive extends ClientDatabase {
  _BlockedArchive() : super.forTesting(NativeDatabase.memory());
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<SnapshotApplyResult> applyPortableVaultArchive({
    required String vaultId,
    required String instanceId,
    required String serverSpaceId,
    required List<SnapshotHead> heads,
    required String? cursor,
    required String serverGeneration,
    required List<ArchivePendingOperation> operations,
    required List<ArchiveConflictBranch> conflicts,
    required List<ArchiveObjectBytes> objects,
    required Map<String, int> sequenceFloors,
  }) async {
    entered.complete();
    await release.future;
    return const SnapshotApplyResult(localConflictIds: []);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SodiumSumo sodium;
  late _Controller controller;
  late _BlockedArchive database;
  late DeviceIdentity device;
  late ApiClient api;
  late Uint8List key;
  final syncRequests = <String?>[];
  setUpAll(() async => sodium = await SodiumSumoInit.init());
  SyncRepository repository(String vaultId) => SyncRepository(
    api: api,
    database: database,
    crypto: VaultCrypto(sodium),
    identity: device,
    serverSpaceId: _space,
    instanceId: _instance,
    vaultId: vaultId,
    keyEpoch: '1',
    membershipVersion: '1',
    serverGeneration: '1',
    vaultKey: key,
    canWrite: true,
  );
  setUp(() {
    syncRequests.clear();
    database = _BlockedArchive();
    api = ApiClient(baseUrl: 'https://workspace.invalid', client: _NoNetwork());
    device = DeviceIdentity.create(sodium);
    key = sodium.randombytes.buf(32);
    controller =
        _Controller(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            repositoryForTesting: repository(_a),
            mobilePushAutoSyncForTesting: () async =>
                syncRequests.add(controller.currentVaultId),
          )
          ..stage = ClientStage.workspace
          ..activeVault = _vault(_a)
          ..instance = const InstanceInfo(
            instanceId: _instance,
            serverSpaceId: _space,
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: [],
          )
          ..api = api;
  });
  tearDown(() async {
    if (!database.release.isCompleted) database.release.complete();
    await controller.closeWorkspace();
    device.dispose();
    key.fillRange(0, key.length, 0);
  });
  test('Files respects terminal connection overrides and never requests a spawned host', () async {
    const host = HostRecord(id: 'h', name: 'Files', address: 'test.invalid');
    controller.hosts.add(host);
    await expectLater(
      controller.openTerminalTabForFiles(host),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'policy',
          'policy refused this connection',
        ),
      ),
    );
    expect(controller.terminalTabs, isEmpty);
  });

  test(
    'a queued group save cannot acquire another Vault after waiting',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final blocking = controller.blockWrites(entered, release);
      await entered.future;
      final pending = controller.saveGroup(_group);
      controller.replaceRecordScopeForTesting(
        repository: repository(_b),
        vault: _vault(_b),
      );
      release.complete();
      await blocking;
      await expectLater(pending, throwsStateError);
      expect(controller.groups, isEmpty);
      expect(await database.countPending(_b), 0);
    },
  );

  StagedVaultArchive stage(Uint8List imported) => StagedVaultArchive(
    sourceInstanceId: _instance,
    serverSpaceId: _space,
    vaultId: _a,
    snapshotId: '66666666-6666-4666-8666-666666666666',
    highWatermark: '0',
    conflictHighWatermark: '0',
    cursor: 'cursor',
    serverGeneration: '1',
    heads: const [],
    operations: const [],
    conflicts: const [],
    objects: const [],
    sequenceFloors: const {},
    epochKeysByVersion: {'1:1': imported},
    recordCount: 0,
    conflictCount: 0,
  );

  test(
    'committed archive keys belong to A when B is selected during import',
    () async {
      controller.session = AuthSession(
        accountId: 'owner',
        deviceId: device.deviceId,
        accessToken: 'synthetic',
        refreshToken: 'unused',
        expiresIn: 3600,
        vaults: [_vault(_a), _vault(_b)],
      );
      final imported = Uint8List.fromList(List.filled(32, 42));
      final applying = controller.applyPortableVaultArchive(stage(imported));
      await database.entered.future;
      final next = repository(_b);
      controller.replaceRecordScopeForTesting(
        repository: next,
        vault: _vault(_b),
      );
      database.release.complete();
      await applying;
      expect(controller.currentVaultId, _b);
      expect(controller.repositoryForTesting, same(next));
      expect(controller.noticeMessage, isNull);
      expect(controller.vaultKeyForTesting(_a), List.filled(32, 42));
      expect(controller.vaultKeyForTesting(_b), isNull);
      expect(imported, everyElement(0));
      expect(syncRequests, [_b]);
      expect(controller.archiveBusy, isFalse);
    },
  );

  test('archive completion after disposal cannot publish keys or restart the workspace', () async {
    final imported = Uint8List.fromList(List.filled(32, 42));
    final archive = stage(imported);
    final applying = controller.applyPortableVaultArchive(archive);
    await database.entered.future;
    final closing = controller.disposeAndDrain();
    database.release.complete();
    await applying;
    await closing;
    expect(controller.vaultKeyForTesting(_a), isNull);
    expect(imported, everyElement(0));
    expect(controller.archiveBusy, isFalse);
  });
}
