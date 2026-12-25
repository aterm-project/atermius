import 'dart:async';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:aterm_client/ui/app_theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

import 'support/settings_navigation.dart';

const _adminId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _ownerId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _memberId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const _disabledId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const _orgId = '11111111-1111-4111-8111-111111111111';
const _orphanId = '22222222-2222-4222-8222-222222222222';
const _vaultId = '99999999-9999-4999-8999-999999999999';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('organizations are a table with paging', (tester) async {
    await _with(tester, (h) async {
      h.api.total = 51;
      await _open(tester);

      final header = find.byKey(const ValueKey('admin_orgs_table_header'));
      final l10n = currentL10n;
      for (final column in [
        l10n.adminOrgName,
        l10n.adminOrgOwners,
        l10n.cloudAccessMembers,
        l10n.cloudAccessTeams,
        l10n.adminOrgVaults,
        l10n.adminUsersColumnCreated,
      ]) {
        expect(
          find.descendant(of: header, matching: find.text(column)),
          findsOneWidget,
          reason: column,
        );
      }
      final first = tester.getRect(_row(_orgId));
      final second = tester.getRect(_row(_orphanId));
      expect(first.height, lessThan(60));
      expect(second.top, greaterThanOrEqualTo(first.bottom));
      expect(find.text('owner@example.test'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('admin_org_no_owner_$_orgId')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('admin_org_no_owner_$_orphanId')),
          matching: find.text(l10n.adminOrgNoActiveOwner),
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.adminOrgShowing(1, 2, 51)), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('admin_orgs_next')));
      expect(h.api.offsets, [0, 50]);
      await _tap(tester, find.byKey(const ValueKey('admin_orgs_previous')));
      expect(h.api.offsets, [0, 50, 0]);
      await _tap(tester, find.byKey(const ValueKey('admin_orgs_refresh')));
      expect(h.api.offsets, [0, 50, 0, 0]);
    });
  });

  testWidgets('a row opens the details beside the table', (tester) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));

      final drawer = find.byKey(const ValueKey('admin_org_drawer_$_orgId'));
      expect(drawer, findsOneWidget);
      final panel = tester.getRect(
        find.ancestor(of: drawer, matching: find.byType(Dialog)),
      );
      expect(panel.right, 1280);
      for (final text in [
        'member@example.test',
        'disabled@example.test',
        'Operations',
      ]) {
        expect(
          find.descendant(of: drawer, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      // Only an active member who is not an owner can be made one.
      expect(_makeOwner(_memberId), findsOneWidget);
      expect(_makeOwner(_ownerId), findsNothing);
      expect(_makeOwner(_disabledId), findsNothing);
      expect(_takeOver, findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('admin_org_tab_2')));
      expect(
        find.text(currentL10n.adminOrgVaultId('99999999')),
        findsOneWidget,
      );
      expect(
        find.text(currentL10n.adminOrgVaultOwner('owner@example.test')),
        findsOneWidget,
      );
    });
  });

  testWidgets(
    'find an active account by email across pages and add to two teams',
    (tester) async {
      await _with(tester, (h) async {
        await _open(tester);
        await _tap(tester, _row(_orgId));
        await _tap(tester, find.byKey(const ValueKey('admin_org_add')));
        expect(
          find.byKey(const ValueKey('admin_org_account_$_disabledId')),
          findsNothing,
        );
        await tester.enterText(
          find.byKey(const ValueKey('admin_org_account_search')),
          'NEW@',
        );
        await tester.pumpAndSettle();
        expect(h.api.accountOffsets, [0, 2]);
        await _tap(
          tester,
          find.byKey(const ValueKey('admin_org_account_$_adminId')),
        );
        for (final id in ['t1', 't2']) {
          await _tap(tester, find.byKey(ValueKey('admin_org_team_choice_$id')));
        }
        final calls = h.api.detailCalls;
        final lists = h.api.offsets.length;
        await _tap(tester, find.byKey(const ValueKey('admin_org_add_confirm')));
        expect(h.api.assignedRoles.single, ('member', null));
        expect(h.api.memberWrites, [
          ('/api/v1/admin/organizations/$_orgId/members/$_adminId', 't1,t2'),
        ]);
        expect(h.api.invitationWrites, isEmpty);
        expect(h.api.ownerWrites, isEmpty);
        expect(h.api.detailCalls, calls + 1);
        expect(h.api.offsets.length, lists + 1);
        expect(find.text('Operations · Engineering'), findsOneWidget);
      });
    },
  );

  testWidgets(
    'team shortcut preselects the team, keeps existing memberships at 360px',
    (tester) async {
      await _with(tester, (h) async {
        tester.view.physicalSize = const Size(360, 720);
        await tester.pumpAndSettle();
        await _open(tester);
        await _tap(tester, _row(_orgId));
        await _tap(tester, find.byKey(const ValueKey('admin_org_tab_1')));
        await _tap(tester, find.byKey(const ValueKey('admin_org_team_add_t2')));
        await _tap(
          tester,
          find.byKey(const ValueKey('admin_org_account_$_memberId')),
        );
        final oldTeam = tester.widget<CheckboxListTile>(
          find.byKey(const ValueKey('admin_org_team_choice_t1')),
        );
        expect(oldTeam.value, isTrue);
        expect(oldTeam.onChanged, isNull);
        expect(
          tester
              .widget<CheckboxListTile>(
                find.byKey(const ValueKey('admin_org_team_choice_t2')),
              )
              .value,
          isTrue,
        );
        await _tap(tester, find.byKey(const ValueKey('admin_org_add_confirm')));
        expect(h.api.memberWrites.single, (
          '/api/v1/admin/organizations/$_orgId/members/$_memberId',
          't2',
        ));
        expect(tester.takeException(), isNull);
      });
    },
  );

  testWidgets(
    'organization access is separate from system roles and ownership',
    (tester) async {
      await _with(tester, (h) async {
        await _open(tester);
        await _tap(tester, _row(_orgId));
        await _tap(
          tester,
          find.byKey(const ValueKey('admin_org_role_$_memberId')),
        );
        expect(find.text(currentL10n.adminRoleAdmin), findsNothing);
        expect(find.text(currentL10n.cloudAccessOrgRoleAdmin), findsOneWidget);
        await _tap(tester, find.text(currentL10n.orgMemberEditor));
        expect(h.api.assignedRoles.single, ('editor', 'member'));
        expect(h.api.ownerWrites, isEmpty);
      });
    },
  );

  testWidgets('administrator invites from organization details', (
    tester,
  ) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      await _tap(tester, find.byKey(const ValueKey('admin_org_invite')));
      await tester.enterText(
        find.byKey(const ValueKey('admin_org_invite_username')),
        'new@example.test',
      );
      await _tap(tester, find.byKey(const ValueKey('admin_org_invite_create')));
      expect(h.api.invitationWrites, [(_orgId, 'new@example.test', 'member')]);
      expect(
        find.byKey(const ValueKey('admin_org_invite_copy')),
        findsOneWidget,
      );
      expect(find.text(currentL10n.cloudAccessShownOnce), findsOneWidget);
      expect(h.api.ownerWrites, isEmpty);
    });
  });

  testWidgets('older servers do not show the invite action', (tester) async {
    await _with(
      tester,
      capabilities: const ['organizations', 'organizations_v2'],
      (h) async {
        await _open(tester);
        await _tap(tester, _row(_orgId));
        expect(find.byKey(const ValueKey('admin_org_invite')), findsNothing);
        expect(find.byKey(const ValueKey('admin_org_add')), findsNothing);
      },
    );
  });

  testWidgets('make owner confirms first, then reloads sheet and table', (
    tester,
  ) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      await _tap(tester, _makeOwner(_memberId));
      expect(find.text(currentL10n.adminOrgOwnerConfirm), findsOneWidget);
      await _tap(tester, find.text(currentL10n.cloudAccessCancel));
      expect(h.api.ownerWrites, isEmpty);

      final details = h.api.detailCalls;
      final lists = h.api.offsets.length;
      await _tap(tester, _makeOwner(_memberId));
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(currentL10n.adminOrgMakeOwner),
        ),
      );
      expect(h.api.ownerWrites, [(_orgId, _memberId)]);
      expect(h.api.detailCalls, details + 1);
      expect(h.api.offsets.length, lists + 1);
      expect(_makeOwner(_memberId), findsNothing);
    });
  });

  testWidgets('take over adds the administrator as an owner', (tester) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      await _tap(tester, _takeOver);
      expect(h.api.ownerWrites, isEmpty);
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(currentL10n.adminOrgTakeOver),
        ),
      );
      expect(h.api.ownerWrites, [(_orgId, _adminId)]);
      expect(_takeOver, findsNothing);
    });
  });

  testWidgets('a refused change says why and reloads', (tester) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      h.api.ownerError = const ApiException(
        statusCode: 409,
        code: 'ORG_MEMBER_REQUIRED',
        message: 'x',
      );
      final details = h.api.detailCalls;
      await _tap(tester, _makeOwner(_memberId));
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(currentL10n.adminOrgMakeOwner),
        ),
      );
      expect(find.text(currentL10n.adminOrgMemberRequired), findsOneWidget);
      expect(h.api.detailCalls, details + 1);
    });
  });

  testWidgets('a result that arrives after the sheet closed is ignored', (
    tester,
  ) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      final gate = h.api.ownerGate = Completer<void>();
      await _tap(tester, _takeOver);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(currentL10n.adminOrgTakeOver),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('admin_org_drawer_close')));
      await tester.pumpAndSettle();
      final details = h.api.detailCalls;
      final lists = h.api.offsets.length;
      gate.complete();
      await tester.pumpAndSettle();
      expect(h.api.detailCalls, details);
      expect(h.api.offsets.length, lists);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('losing administrator access closes the sheet', (tester) async {
    await _with(tester, (h) async {
      await _open(tester);
      await _tap(tester, _row(_orgId));
      h.app
        ..account = _profile(isAdmin: false)
        ..setStage(ClientStage.workspace);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('admin_org_drawer_$_orgId')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('admin_orgs_table')), findsNothing);
    });
  });

  testWidgets('a failed list can be retried', (tester) async {
    await _with(tester, (h) async {
      h.api.listError = const ApiException(
        statusCode: 500,
        code: 'INTERNAL',
        message: 'x',
      );
      await _open(tester);
      expect(find.text(currentL10n.cloudAccessErrorGeneric), findsOneWidget);
      expect(find.byKey(const ValueKey('admin_orgs_table')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('admin_orgs_retry')));
      expect(find.text(currentL10n.cloudAccessErrorGeneric), findsNothing);
      expect(find.byKey(const ValueKey('admin_orgs_table')), findsOneWidget);
    });
  });

  testWidgets('an empty instance says so', (tester) async {
    await _with(tester, (h) async {
      h.api
        ..empty = true
        ..total = 0;
      await _open(tester);
      expect(find.text(currentL10n.adminOrgEmpty), findsOneWidget);
      expect(find.byKey(const ValueKey('admin_orgs_table')), findsNothing);
    });
  });

  testWidgets('hidden without the capability', (tester) async {
    await _with(tester, capabilities: const ['organizations'], (h) async {
      expect(
        find.byKey(const ValueKey('settings_category_users')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('settings_category_organizations')),
        findsNothing,
      );
      expect(h.api.offsets, isEmpty);
    });
  });

  testWidgets('hidden from non-administrators', (tester) async {
    await _with(tester, isAdmin: false, (h) async {
      expect(
        find.byKey(const ValueKey('settings_category_organizations')),
        findsNothing,
      );
      expect(h.api.offsets, isEmpty);
    });
  });

  testWidgets('fits a 360 px window', (tester) async {
    await _with(tester, (h) async {
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      await _open(tester);
      expect(
        find.byKey(const ValueKey('admin_orgs_table_header')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await _tap(tester, _row(_orphanId));
      expect(
        find.byKey(const ValueKey('admin_org_drawer_$_orphanId')),
        findsOneWidget,
      );
      await tester.ensureVisible(_makeOwner(_memberId));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}

final _takeOver = find.byKey(const ValueKey('admin_org_take_over'));
Finder _row(String id) => find.byKey(ValueKey('admin_org_$id'));
Finder _makeOwner(String id) =>
    find.byKey(ValueKey('admin_org_make_owner_$id'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester) async {
  await openSettingsCategory(tester, 'organizations');
  await tester.pumpAndSettle();
}

AccountProfile _profile({required bool isAdmin}) => AccountProfile(
  accountId: _adminId,
  deviceId: 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
  accountKeyEnvelopeVersion: 1,
  accountKeyEnvelope: const {},
  policy: {'instance_admin': isAdmin},
);

typedef _Harness = ({AppController app, _Api api});

Future<void> _with(
  WidgetTester tester,
  Future<void> Function(_Harness harness) body, {
  bool isAdmin = true,
  List<String> capabilities = const [
    'organizations',
    'organizations_v2',
    'admin_org_invitations_v1',
    'admin_org_members_v1',
  ],
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final api = _Api();
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
        )
        ..api = api
        ..stage = ClientStage.workspace
        ..page = WorkspacePage.admin
        ..account = _profile(isAdmin: isAdmin)
        ..instance = InstanceInfo(
          instanceId: 'test-instance',
          serverSpaceId: 'test-space',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: capabilities,
        );
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AppShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    await body((app: app, api: api));
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
    api.close();
    await database.close();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  }
}

class _Api extends ApiClient {
  _Api()
    : super(
        baseUrl: 'https://admin-organizations.example.test',
        client: MockClient((_) async => throw StateError('Unexpected request')),
      );

  final offsets = <int>[];
  final assignedRoles = <(String?, String?)>[];
  final memberWrites = <(String, String)>[];
  final accountOffsets = <int>[];
  final ownerWrites = <(String, String)>[];
  final invitationWrites = <(String, String?, String)>[];
  final owners = <String>{_ownerId};
  int detailCalls = 0;
  int total = 2;
  bool empty = false;
  ApiException? listError;
  ApiException? ownerError;
  Completer<void>? ownerGate;

  Map<String, dynamic> _summary(String id) => {
    'org_id': id,
    'name': id == _orgId ? 'Example Works' : 'Orphaned organization',
    'created_at': '2026-09-29T12:30:00Z',
    'member_count': 3,
    'team_count': 2,
    'vault_count': 1,
    'active_owner_count': id == _orgId ? 1 : 0,
    'owner_usernames': id == _orgId ? ['owner@example.test'] : <String>[],
  };

  Map<String, dynamic> _member(String id, String name, String status) => {
    'user_id': id,
    'username': name,
    'role': owners.contains(id) ? 'owner' : 'member',
    'status': status,
    'team_ids': id == _memberId
        ? ['t1']
        : id == _adminId
        ? ['t1', 't2']
        : [],
    'joined_at': '2026-09-29T12:30:00Z',
  };

  @override
  Future<AdminAccountPage> adminAccounts({
    int limit = 50,
    int offset = 0,
  }) async {
    accountOffsets.add(offset);
    final accounts = [
      for (final id in [_memberId, _disabledId, _adminId])
        AdminAccountMetadata(
          userId: id,
          username: id == _adminId ? 'alex' : 'other',
          email: id == _adminId ? 'new@example.test' : null,
          status: id == _disabledId ? 'disabled' : 'active',
          createdAt: DateTime.utc(2026),
          activeDeviceCount: 0,
          activeSessionCount: 0,
        ),
    ];
    return AdminAccountPage(
      accounts: accounts.skip(offset).take(2).toList(),
      total: 3,
      limit: 2,
      offset: offset,
    );
  }

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) async {
    if (path == '/api/v1/admin/organizations') {
      final offset = int.parse(query!['offset']!);
      offsets.add(offset);
      if (listError case final error?) {
        listError = null;
        throw error;
      }
      return {
        'organizations': [
          if (!empty) ...[_summary(_orgId), _summary(_orphanId)],
        ],
        'total': total,
        'limit': 50,
        'offset': offset,
      };
    }
    if (path.startsWith('/api/v1/admin/organizations/')) {
      detailCalls++;
      return {
        ..._summary(path.split('/').last),
        'organization_roles_v1': true,
        'members': [
          _member(_ownerId, 'owner@example.test', 'active'),
          _member(_memberId, 'member@example.test', 'active'),
          _member(_disabledId, 'disabled@example.test', 'disabled'),
          if (owners.contains(_adminId) || memberWrites.isNotEmpty)
            _member(_adminId, 'admin@example.test', 'active'),
        ],
        'teams': [
          {'team_id': 't1', 'name': 'Operations', 'member_count': 1},
          {'team_id': 't2', 'name': 'Engineering', 'member_count': 0},
        ],
        'vaults': [
          {'vault_id': _vaultId, 'owner_username': 'owner@example.test'},
        ],
      };
    }
    // Everything else the workspace shell may ask for is not under test.
    throw const ApiException(statusCode: 404, code: 'NOT_FOUND', message: '');
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, Object?> body = const {},
  ]) async {
    if (path.endsWith('/invitations')) {
      invitationWrites.add((
        path.split('/')[5],
        body['intended_username'] as String?,
        body['role'] as String,
      ));
      return {'token': 'test-token'};
    }
    throw const ApiException(statusCode: 404, code: 'NOT_FOUND', message: '');
  }

  @override
  Future<Map<String, dynamic>> put(
    String path,
    Map<String, Object?> body,
  ) async {
    if (path.contains('/members/')) {
      assignedRoles.add((
        body['role'] as String?,
        body['expected_role'] as String?,
      ));
      memberWrites.add((path, (body['team_ids'] as List).join(',')));
      return {'role': 'member'};
    }
    final orgId = path.split('/')[5];
    ownerWrites.add((orgId, body['user_id'] as String));
    if (ownerGate case final gate?) await gate.future;
    if (ownerError case final error?) throw error;
    owners.add(body['user_id'] as String);
    return {'org_id': orgId, 'user_id': body['user_id'], 'role': 'owner'};
  }
}
