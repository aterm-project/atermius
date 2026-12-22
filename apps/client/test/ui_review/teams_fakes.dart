// Synthetic server and controller for the organization and Vault review.
import 'dart:convert';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/domain/vault_managers.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support.dart';

const orgId = '10000000-0000-4000-8000-000000000001';
const teamA = '20000000-0000-4000-8000-000000000001';
const teamB = '20000000-0000-4000-8000-000000000002';
const me = '30000000-0000-4000-8000-000000000001';
const bea = '30000000-0000-4000-8000-000000000002';
const cy = '30000000-0000-4000-8000-000000000003';
const dee = '30000000-0000-4000-8000-000000000004';
const vault2 = '40000000-0000-4000-8000-000000000001';

const longMail = 'alexandra.vanderbilt-oconnor@engineering.example.test';
const longOrg =
    'Atermius Site Reliability Engineering (Europe, Middle East and Africa)';
const longTeam = 'European customer database administrators on call';
const longVault = 'Production databases and their read replicas (EU)';

class OrgServer {
  /// Role in the organization.
  String role = 'owner';
  bool empty = false;
  bool attached = true;

  /// Every read fails.
  bool down = false;

  /// Reads never answer.
  bool slow = false;

  List<Map<String, Object?>> get members => [
    {'user_id': me, 'username': 'ada@example.test', 'role': role},
    if (!empty) ...[
      {'user_id': bea, 'username': longMail, 'role': 'admin'},
      {'user_id': cy, 'username': 'cy@example.test', 'role': 'member'},
      {'user_id': dee, 'username': '王小明@example.test', 'role': 'member'},
    ],
  ];

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path.replaceFirst('/api/v1', '');
    if (slow) await Future<void>.delayed(const Duration(minutes: 5));
    if (down) return _json({'error': {'code': 'X', 'message': 'x'}}, 500);
    if (request.method != 'GET') {
      if (path == '/org-invitations/inspect') {
        return _json({
          'name': longOrg,
          'invited_by': longMail,
          'role': 'member',
        });
      }
      if (path.endsWith('/invitations')) return _json({'token': 'a' * 43});
      return _json({});
    }
    return switch (path) {
      '/orgs' => _json({
        'organizations': [
          if (!empty) ...[
            {'org_id': orgId, 'name': longOrg, 'role': role, 'member_count': 4},
            {
              'org_id': 'o2',
              'name': '运维团队',
              'role': 'member',
              'member_count': 1,
            },
          ],
        ],
        'can_create': true,
      }),
      '/orgs/$orgId' => _json({
        'org_id': orgId,
        'name': longOrg,
        'revision': 7,
        'role': role,
        'members': members,
        'teams': [
          if (!empty) ...[
            {
              'team_id': teamA,
              'name': longTeam,
              'revision': 4,
              'member_user_ids': [bea, cy],
            },
            {
              'team_id': teamB,
              'name': 'On call',
              'revision': 1,
              'member_user_ids': <String>[],
            },
          ],
        ],
        'vaults': [
          {'vault_id': reviewVaultId, 'owner_username': 'ada@example.test'},
        ],
      }),
      '/orgs/$orgId/invitations' => _json({
        'invitations': [
          if (!empty)
            for (final (i, status) in [
              'pending',
              'accepted',
              'revoked',
              'expired',
            ].indexed)
              {
                'invitation_id': 'i$i',
                'intended_username': i == 1 ? null : longMail,
                'role': i == 2 ? 'admin' : 'member',
                'status': status,
                'expires_at': '2026-12-30T12:00:00Z',
              },
        ],
      }),
      '/orgs/$orgId/todo' => _json({
        if (!empty) ...{
          'waiting_for_owner': [
            {
              'vault_id': reviewVaultId,
              'owner_username': longMail,
              'usernames': ['cy@example.test', '王小明@example.test'],
            },
          ],
          'single_key_holder': [
            {
              'vault_id': vault2,
              'owner_username': 'ada@example.test',
              'usernames': <String>[],
              'managers': <String>[],
            },
          ],
          'inactive_owner': [
            {
              'vault_id': vault2,
              'owner_username': 'cy@example.test',
              'usernames': <String>[],
              'managers': [longMail],
            },
          ],
        },
      }),
      '/orgs/$orgId/audit' => _json({
        'events': [
          if (!empty)
            for (final (i, action) in [
              'org.created',
              'org.member_role_changed',
              'org.invitation_created',
              'org.vault_attached',
              'org.grant_set',
              'team.members_replaced',
              'org.owner_set_by_admin',
            ].indexed)
              {
                'event_id': 'e$i',
                'action': action,
                'actor_username': i.isEven ? longMail : 'ada@example.test',
                'subject_type': action.startsWith('team') || i == 4
                    ? 'team'
                    : i == 3
                    ? 'vault'
                    : 'user',
                'subject_id': i == 3 ? reviewVaultId : teamA,
                'subject_name': i == 3 ? null : longTeam,
                'role': i == 1 || i == 4 ? 'editor' : null,
                'vault_id': i == 4 ? reviewVaultId : null,
                'occurred_at': '2026-12-2${i}T08:30:00Z',
              },
        ],
        'next_before': empty ? null : 5,
      }),
      '/vaults/$reviewVaultId/grants' => _json({
        'organization': attached ? {'org_id': orgId, 'name': longOrg} : null,
        'grants_revision': 2,
        'caller_is_vault_owner': true,
        'grants': [
          if (!empty && attached) ...[
            {
              'principal_type': 'team',
              'principal_id': teamA,
              'name': longTeam,
              'role': 'editor',
            },
            {
              'principal_type': 'user',
              'principal_id': cy,
              'name': longMail,
              'role': 'viewer',
            },
          ],
        ],
      }),
      '/vaults/$reviewVaultId/key-distribution' => _json({
        'pending_additions': [
          if (!empty) ...[
            {
              'user_id': bea,
              'username': longMail,
              'desired_role': 'editor',
              'status': 'waiting_for_owner',
              'admin_visible': true,
              'device_cards': [
                {
                  'card': {
                    'device': {
                      'encryption_public_key': base64Url
                          .encode(List.filled(32, 7))
                          .replaceAll('=', ''),
                    },
                  },
                },
              ],
            },
            {
              'user_id': cy,
              'username': 'cy@example.test',
              'desired_role': 'viewer',
              'status': 'role_differs',
              'device_cards': <Object>[],
            },
            {
              'user_id': dee,
              'username': '王小明@example.test',
              'desired_role': 'viewer',
              'status': 'waiting_for_device',
              'device_cards': <Object>[],
            },
          ],
        ],
        'pending_removals': [
          if (!empty) {'user_id': dee, 'username': longMail},
        ],
        'restricted_to_viewer': [
          if (!empty) {'user_id': cy, 'username': 'cy@example.test'},
        ],
      }),
      '/vaults/$reviewVaultId/share-links' || '/vaults/$reviewVaultId/links' =>
        _json({
          'links': [
            if (!empty)
              for (final (i, status) in [
                'active',
                'paused',
                'expired',
                'revoked',
              ].indexed)
                {
                  'link_id': 'l$i',
                  'vault_id': reviewVaultId,
                  'slug': i == 0
                      ? 'production-database-maintenance-window'
                      : 'k3Jd9x$i',
                  'status': status,
                  'revision': 1,
                  'expires_at': '2026-12-30T12:00:00Z',
                  'redemptions': i,
                  'max_redemptions': i == 0 ? null : 5,
                  'active_sessions': i == 0 ? 2 : 0,
                  'targets': [
                    {'host_record_id': 'h2', 'target_id': 't$i'},
                  ],
                },
          ],
        }),
      _ when path.endsWith('/activity') => _json({
        'sessions': [
          if (!empty) ...[
            {
              'guest_session_id': 's1',
              'ip_prefix': '203.0.113.0/24',
              'ua_family': 'Chrome',
              'live_connections': 1,
              'active': true,
              'created_at': '2026-12-22T08:00:00Z',
            },
            {
              'guest_session_id': 's2',
              'ip_prefix': '2001:db8:85a3::/48',
              'ua_family': 'Firefox',
              'active': false,
              'end_reason': 'terminated_by_owner',
            },
          ],
        ],
        'events': [
          if (!empty)
            for (var i = 0; i < 4; i++)
              {
                'occurred_at': '2026-12-22T08:0$i:00Z',
                'action': ['share_link.redeemed', 'gateway.connection_started'][i % 2],
                'result': 'success',
              },
        ],
      }),
      _ => _json({'error': {'code': 'NOT_FOUND', 'message': path}}, 404),
    };
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

class TeamApp extends AppController {
  TeamApp({
    required super.sodium,
    required super.database,
    required super.secureStore,
  }) : super(
         membersPresenceRefreshIntervalForTesting: const Duration(hours: 1),
       );

  List<VaultDescriptor> list = [];
  bool canSucceed = false;
  List<VaultPresenceDevice> presence = [];

  @override
  Future<Object?> selectVaultForOperation(String vaultId) async => vaultId;
  @override
  List<VaultDescriptor> get vaults => list;
  @override
  String get currentVaultName => vaultNameFor(activeVault?.id ?? '');
  @override
  String vaultNameFor(String vaultId) =>
      vaultId == reviewVaultId ? longVault : 'Personal';
  @override
  ({String id, String name})? vaultOrganization(String vaultId) =>
      vaultId == reviewVaultId ? (id: orgId, name: longOrg) : null;
  @override
  Future<void> refreshVaultOrganizations() async {}
  @override
  Future<void> refreshVaultMembers({String? vaultId}) async {}
  @override
  Future<void> refreshVaultPresenceList({String? vaultId}) async {}
  @override
  List<VaultPresenceDevice> get vaultPresenceDevices => presence;
  @override
  Future<VaultManagersOverview> loadVaultManagers(String vaultId) async =>
      VaultManagersOverview(
        unreadyDevices: const [],
        canSucceed: canSucceed,
        ownerUsername: longMail,
      );
}

/// [role] is this account's role in the selected Vault.
Future<(TeamApp, ClientDatabase)> teamApp(
  OrgServer server, {
  String role = 'owner',
  bool manager = false,
  WorkspacePage page = WorkspacePage.settings,
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final app = TeamApp(
    sodium: sodium,
    database: database,
    secureStore: ClientSecureStore(),
  );
  final active = VaultDescriptor(
    id: reviewVaultId,
    role: role,
    activeKeyEpoch: '3',
    membershipVersion: '7',
    canWrite: role != 'viewer',
  );
  app
    ..stage = ClientStage.workspace
    ..page = page
    ..activeVault = active
    ..list = [
      active,
      const VaultDescriptor(
        id: vault2,
        role: 'owner',
        activeKeyEpoch: '1',
        membershipVersion: '1',
      ),
    ]
    ..api = (ApiClient(
      baseUrl: 'https://teams.example.test',
      client: MockClient(server.handle),
    )..accessToken = 'test')
    ..instance = InstanceInfo(
      instanceId: reviewVaultId,
      serverSpaceId: reviewVaultId,
      generation: reviewVaultId,
      protocolVersion: 1,
      setupRequired: false,
      capabilities: const [
        'organizations',
        'organizations_v2',
        'share_links',
        'share_gateway_ssh',
        'share_gateway_rdp',
        'membership_roles_v2',
        'instance_roles_v1',
      ],
    )
    ..account = AccountProfile(
      accountId: me,
      deviceId: me,
      accountKeyEnvelopeVersion: 1,
      accountKeyEnvelope: const {},
    )
    ..setVaultAuthorityForTesting(
      reviewVaultId,
      owner: role == 'owner' ? me : bea,
      managers: {if (manager) me, if (role == 'owner') bea},
    );
  app.hosts.addAll([
    const HostRecord(
      id: 'h2',
      name: 'build-windows-runner',
      address: '10.0.3.40',
      port: 3389,
      username: 'Administrator',
      protocol: HostProtocol.rdp,
      credentialId: 'c1',
      rdpCertificateSha256: 'abababababababababababababababab',
    ),
  ]);
  app.credentials.add(
    const CredentialRecord(id: 'c1', name: 'Windows', username: 'admin'),
  );
  app.vaultMembers = [
    if (!server.empty) ...[
      {
        'user_id': role == 'owner' ? me : bea,
        'username': longMail,
        'role': 'owner',
        'state': 'active',
      },
      {
        'user_id': role == 'owner' ? bea : me,
        'username': 'ada@example.test',
        'role': role == 'viewer' ? 'viewer' : 'editor',
        'state': 'active',
      },
      {
        'user_id': cy,
        'username': 'cy@example.test',
        'role': 'viewer',
        'state': 'active',
      },
      {
        'user_id': dee,
        'username': '王小明@example.test',
        'role': 'editor',
        'state': 'invited',
        'invitation': {
          'status': 'pending',
          'expires_at': '2026-12-30T12:30:00Z',
        },
      },
      {
        'user_id': '30000000-0000-4000-8000-000000000009',
        'username': 'gone@example.test',
        'role': 'editor',
        'state': 'revoked',
      },
    ],
  ];
  app.presence = [
    VaultPresenceDevice(
      userId: cy,
      deviceId: cy,
      lastSeenAt: DateTime.utc(2026, 12, 22, 8),
    ),
  ];
  return (app, database);
}

/// A page whose context opens dialogs.
class Launcher extends StatelessWidget {
  const Launcher({required this.onContext, super.key});
  final ValueChanged<BuildContext> onContext;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Builder(
      builder: (context) {
        onContext(context);
        return const SizedBox.expand();
      },
    ),
  );
}

Future<void> tapShown(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await settleUi(tester);
  await tester.tap(finder);
  await settleUi(tester);
}
