// A signed-in controller with data for every Settings section.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/conflict_feed.dart';
import 'package:aterm_client/domain/credential_conflict_merge.dart';
import 'package:aterm_client/domain/host_security_conflict_merge.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/domain/known_host.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

const _otherVault = '22222222-2222-4222-8222-222222222222';
const _device = '44444444-4444-4444-8444-444444444444';

class SettingsReviewController extends AppController {
  SettingsReviewController({
    required super.sodium,
    required super.database,
    required super.secureStore,
  });

  bool canWrite = true;
  bool prefConflicts = false;

  @override
  bool get hasDefaultSectionPreferenceConflict => prefConflicts;
  @override
  bool get hasTerminalFontSizePreferenceConflict => prefConflicts;
  @override
  bool get hasTerminalThemePreferenceConflict => prefConflicts;
  @override
  bool get hasTerminalShortcutsPreferenceConflict => prefConflicts;
  @override
  List<VaultPreferenceRecord> get defaultSectionConflictCandidates =>
      prefConflicts
      ? [
          VaultPreferenceRecord.defaultWorkspaceSection(value: 'hosts'),
          VaultPreferenceRecord.defaultWorkspaceSection(value: 'groups'),
        ]
      : const [];
  @override
  List<VaultPreferenceRecord> get terminalFontSizeConflictCandidates =>
      prefConflicts
      ? [VaultPreferenceRecord.terminalFontSize(fontSize: 14)]
      : const [];
  @override
  List<VaultPreferenceRecord> get terminalThemeConflictCandidates =>
      const [];
  @override
  List<VaultPreferenceRecord> get terminalShortcutsConflictCandidates =>
      const [];

  @override
  Future<bool> isPasswordCredentialMergeEligible({
    required String conflictId,
  }) async => true;

  @override
  Future<CredentialConflictMergePreview?> loadCredentialConflictMergePreview({
    required String conflictId,
  }) async => const CredentialConflictMergePreview(
    conflictId: '88888888-8888-4888-8888-888888888888',
    recordId: 'c-pw',
    branchRevisionId: '99999999-9999-4999-8999-999999999999',
    currentHeadRevisionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    name: CredentialConflictMergeFieldPreview(
      localValue: 'Operations deploy key (old laptop, before the rotation)',
      remoteValue: 'Operations deploy key',
    ),
    username: CredentialConflictMergeFieldPreview(
      localValue: 'deploy',
      remoteValue: 'deploy',
    ),
    secret: CredentialConflictMergeFieldPreview(
      localValue: 'one',
      remoteValue: 'two',
    ),
  );

  @override
  Future<HostSecurityConflictMergePreview?>
  loadHostSecurityConflictMergePreview({required String conflictId}) async =>
      const HostSecurityConflictMergePreview(
        conflictId: '88888888-8888-4888-8888-888888888888',
        recordId: 'h1',
        branchRevisionId: '99999999-9999-4999-8999-999999999999',
        baseRevisionId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        currentHeadRevisionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        fields: [
          HostSecurityFieldPreview(
            label: 'Address',
            base: 'prod.example.test',
            conflict: 'a-very-long-staging-host-name.internal.example.test',
            current: 'prod.example.test',
          ),
          HostSecurityFieldPreview(
            label: 'Port',
            base: '22',
            conflict: '22',
            current: '2202',
          ),
          HostSecurityFieldPreview(
            label: 'Jump Host route',
            base: 'Not configured',
            conflict: 'Host 12345678…',
            current: 'Host 87654321…',
          ),
        ],
      );

  @override
  List<VaultDescriptor> get vaults => [
    VaultDescriptor(
      id: reviewVaultId,
      role: canWrite ? 'owner' : 'viewer',
      activeKeyEpoch: '1',
      membershipVersion: '1',
      canWrite: canWrite,
    ),
    const VaultDescriptor(
      id: _otherVault,
      role: 'editor',
      activeKeyEpoch: '1',
      membershipVersion: '1',
    ),
    const VaultDescriptor(
      id: '33333333-3333-4333-8333-333333333333',
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
      status: 'deleting',
      canCancel: true,
      requestedAt: '2026-12-20T10:00:00Z',
      purgeAfter: '2027-01-20T10:00:00Z',
    ),
  ];

  @override
  bool get mobilePushSupported => true;
  @override
  bool get mobilePushConfigured => true;
}

Future<(SettingsReviewController, ClientDatabase)> settingsController({
  bool canWrite = true,
  bool prefConflicts = false,
  bool conflicts = false,
  String syncStatus = 'idle',
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app =
      SettingsReviewController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
        )
        ..canWrite = canWrite
        ..prefConflicts = prefConflicts
        ..stage = ClientStage.workspace
        ..page = WorkspacePage.settings
        ..activeVault = VaultDescriptor(
          id: reviewVaultId,
          role: canWrite ? 'owner' : 'viewer',
          activeKeyEpoch: '1',
          membershipVersion: '1',
          canWrite: canWrite,
        );
  app
    ..account = const AccountProfile(
      accountId: '55555555-5555-4555-8555-555555555555',
      deviceId: _device,
      accountKeyEnvelopeVersion: 1,
      accountKeyEnvelope: {},
    )
    ..identity = DeviceIdentity(
      deviceId: _device,
      signing: sodium.crypto.sign.keyPair(),
      encryption: sodium.crypto.box.keyPair(),
    )
    ..serverUrl = 'https://terminal.example.invalid'
    ..instance = InstanceInfo(
      instanceId: '66666666-6666-4666-8666-666666666666',
      serverSpaceId: '77777777-7777-4777-8777-777777777777',
      generation: '1',
      protocolVersion: 1,
      setupRequired: false,
      capabilities: const [
        'sync_v1',
        'team_vaults',
        'device_code_login',
        'ssh_relay',
        'record_history',
      ],
      signingPublicKey: 'q6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s',
    )
    ..mobilePushEnabled = true
    ..syncStatus = syncStatus
    ..lastSuccessfulSyncAt = DateTime.now().subtract(
      const Duration(minutes: 5),
    );
  app.knownHosts.addAll([
    for (final (host, port) in const [
      ('10.0.1.21', 22),
      ('a-very-long-host-name-that-people-really-type.internal.example', 22022),
      ('2001:db8:85a3::8a2e:370:7334', 22),
    ])
      KnownHostRecord.approve(
        host: host,
        port: port,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
        approvalSource: KnownHostApprovalSource.values.first,
        approvedByDeviceId: _device,
        approvedAt: DateTime.utc(2026, 12, 1, 8, 30),
      ),
  ]);
  if (conflicts) {
    app.hosts.add(
      const HostRecord(
        id: 'h1',
        name: 'Production web server with a rather long name',
        address: '192.0.2.10',
        username: 'deploy',
      ),
    );
    app
      ..openConflicts = [
        {
          'conflict_id': '88888888-8888-4888-8888-888888888888',
          'record_id': 'h1',
          'kind': 'delete_edit',
          'branch_envelope': {
            'header': {
              'revision_id': '99999999-9999-4999-8999-999999999999',
              'operation': 'update',
            },
          },
          'remote_envelope': {
            'header': {
              'revision_id': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              'operation': 'delete',
            },
          },
        },
        {
          'conflict_id': 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
          'record_id': 'h2',
          'kind': 'record_redacted',
          'redaction_proof': {
            'redaction_id': 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
          },
        },
      ]
      ..feedConflictItems = [
        const ConflictFeedReviewItem(
          conflictId: '88888888-8888-4888-8888-888888888888',
          recordId: 'h1',
          seq: '17',
          createdAt: '2026-09-27T18:00:00Z',
          serverGeneration: '1',
          partitionId: 'partition-1',
          baseRevisionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          branchRevisionId: '99999999-9999-4999-8999-999999999999',
          branchDeviceId: _device,
          branchOperation: 'update',
          keyEpoch: '1',
          membershipVersion: '1',
          currentHeadRevisionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          currentHeadExists: true,
          currentHeadDeleted: true,
          currentHeadCommitted: true,
          isVerified: true,
          verificationError: null,
          isResolved: false,
          resolutionState: null,
        ),
      ];
  }
  return (app, database);
}

Future<Uint8List> reviewWallpaperPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 640, 400),
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(640, 400), [
        const Color(0xFFFFE082),
        const Color(0xFF1A237E),
      ]),
  );
  final image = await recorder.endRecording().toImage(640, 400);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}
