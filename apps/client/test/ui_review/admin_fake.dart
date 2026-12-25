// An in-memory server for the admin console review; see admin_review_test.dart.
import 'dart:async';
import 'dart:convert';


import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sodium/sodium_sumo.dart';

/// How full the lists are, or why they do not load.
enum AdminData { many, one, empty, error, loading }

String uid(int n) => '30000000-0000-4000-8000-${'$n'.padLeft(12, '0')}';
const _org = '10000000-0000-4000-8000-000000000001';

const _longName =
    'alexandra.konstantinopolskaya-wintermantel@engineering.subsidiary.example';

const _all = [
  'accounts.read',
  'accounts.write',
  'audit.read',
  'organizations.read',
  'organizations.write',
  'overview.read',
  'roles.write',
  'vaults.quota',
  'vaults.read',
];

Map<String, Object?> _policy(String kind) => switch (kind) {
  'root' => {
    'instance_admin': true,
    'instance_role': 'root',
    'instance_capabilities': [..._all, 'root'],
  },
  'admin' => {
    'instance_admin': false,
    'instance_role': 'admin',
    'instance_capabilities': [
      for (final c in _all)
        if (c != 'roles.write') c,
    ],
  },
  _ => {
    'instance_admin': false,
    'instance_role': 'auditor',
    'instance_capabilities': [
      'accounts.read',
      'audit.read',
      'organizations.read',
      'overview.read',
      'vaults.read',
    ],
  },
};

class AdminFake {
  AdminFake(this.data);

  final AdminData data;

  int get _total => switch (data) {
    AdminData.many => 63,
    AdminData.one => 1,
    _ => 0,
  };

  String _name(int i) => switch (i) {
    0 => 'ada',
    1 => _longName,
    2 => 'bea',
    3 => '李雷',
    _ => 'member-${'$i'.padLeft(2, '0')}',
  };

  Map<String, Object?> _page(
    String key,
    http.Request request,
    Object Function(int i) row, {
    int? total,
  }) {
    final all = total ?? _total;
    final limit = int.parse(request.url.queryParameters['limit'] ?? '50');
    final offset = int.parse(request.url.queryParameters['offset'] ?? '0');
    return {
      key: [for (var i = offset; i < all && i < offset + limit; i++) row(i)],
      'total': all,
      'limit': limit,
      'offset': offset,
    };
  }

  Object _account(int i) => {
    'user_id': uid(i + 1),
    'username': _name(i),
    'email': i.isEven ? '${_name(i).split('@').first}@example.test' : null,
    'status': switch (i) {
      1 => 'disabled',
      5 => 'deleting',
      _ => 'active',
    },
    'created_at': '2026-09-29T12:30:00Z',
    'active_device_count': i == 1 ? 12345 : 2,
    'active_session_count': i == 1 ? 0 : 3,
  };

  Object _role(int i) => {
    'user_id': uid(i + 1),
    'username': _name(i),
    'role': i == 0 ? 'root' : (i.isEven ? 'auditor' : 'admin'),
    'status': 'active',
    'mfa_enabled': i != 1,
    'granted_by_username': i == 0 ? null : 'ada',
    'granted_at': i == 0 ? null : '2026-12-20T00:00:00Z',
  };

  Object _orgSummary(int i) => {
    'org_id': i == 0 ? _org : uid(900 + i),
    'name': switch (i) {
      0 => 'Operations',
      1 => 'The European customer databases and read replicas organization',
      _ => 'Team $i',
    },
    'created_at': '2026-09-29T12:30:00Z',
    'member_count': 3,
    'team_count': 1,
    'vault_count': 1,
    'active_owner_count': i == 1 ? 0 : 1,
    'owner_usernames': i == 1 ? <String>[] : [_name(0), if (i == 2) _longName],
  };

  Object _vault(int i) => {
    'vault_id': uid(700 + i),
    'owner_user_id': uid(i + 1),
    'owner_username': _name(i),
    'state': i == 2 ? 'deleting' : 'active',
    'stored_bytes': i == 1 ? 1020 * 1024 * 1024 : 2048,
    'reserved_upload_bytes': 512,
    'quota_bytes': 1024 * 1024 * 1024,
    'created_at': '2026-09-01T00:00:00Z',
  };

  Object _session(int i) => {
    'session_id': uid(500 + i),
    'device_id': uid(600 + i),
    'device_name': switch (i) {
      0 => 'Linux workstation',
      1 => 'Pixel 9 Pro Fold in the drawer of the second floor meeting room',
      _ => 'Device $i',
    },
    'created_at': '2026-09-28T09:00:00Z',
    'access_expires_at': '2026-09-29T09:00:00Z',
    'refresh_expires_at': '2026-10-29T09:00:00Z',
    'active': i != 2,
    'revoked_at': i == 2 ? '2026-09-28T10:00:00Z' : null,
  };

  Object _invitation(int i) => {
    'invitation_id': uid(400 + i),
    'username': _name(i + 1),
    'created_at': '2026-10-01T09:00:00Z',
    'expires_at': '2026-10-08T09:00:00Z',
    'status': switch (i) {
      1 => 'consumed',
      2 => 'revoked',
      3 => 'expired',
      _ => 'pending',
    },
    'issued_by': i == 2 ? null : _name(i == 1 ? 1 : 0),
  };

  Object _audit(int i) => {
    'event_id': '${1000 - i}',
    'scope': 'instance',
    'actor_user_id': i == 3 ? null : uid(1),
    'actor_device_id': i == 3 ? null : uid(600),
    'action': switch (i % 3) {
      0 => 'admin.vault_quota_set',
      1 => 'admin.account_status_set',
      _ => 'admin.account_sessions_revoked',
    },
    'resource_type': i % 3 == 0 ? 'vault' : 'account',
    'resource_id': i == 3 ? null : 'a1' * 32,
    'result': i == 1 ? 'failure' : 'success',
    'occurred_at': '2026-09-29T13:45:00Z',
    'source': i == 3 ? 'maintenance' : 'api',
  };

  Object _job(int i) {
    final action = switch (i) {
      0 => 'restore',
      1 => 'backup',
      _ => 'maintenance',
    };
    final status = i == 2 ? 'failed' : 'succeeded';
    return {
      'job_id': uid(800 + i),
      'request_id': uid(850 + i),
      'action': action,
      'status': status,
      'requested_at': '2026-09-29T10:00:00Z',
      'started_at': '2026-09-29T10:00:01Z',
      'finished_at': '2026-09-29T10:00:02Z',
      'result_code': status == 'failed' ? 'maintenance_failed' : 'completed',
      'archive_id': action == 'maintenance' ? null : uid(300),
      'archive_source': action == 'restore' ? 'local' : null,
      'restore_stage_status': action == 'restore' ? 'ready' : null,
    };
  }

  Object? _get(String path, http.Request request) {
    if (path == '/admin/overview') {
      return {
        'instance': {
          'instance_id': uid(1111),
          'server_space_id': uid(2222),
          'generation': '7',
          'protocol_version': 2,
        },
        'counts': {
          'accounts_total': 1234567,
          'accounts_active': 1234000,
          'accounts_disabled': 567,
          'accounts_deleting': 0,
          'devices_active': 4,
          'vaults_active': 1,
          'vaults_deleting': 0,
          'stored_bytes': 2048,
          'reserved_upload_bytes': 0,
          'vault_quota_bytes': 1048576,
        },
        'relay': {'enabled': true, 'max_connections_per_user': 64},
        'database_encryption': 'enabled',
        'generated_at': '2026-09-29T12:30:00Z',
      };
    }
    if (path == '/admin/push-health') {
      Object provider(String name, bool configured, int dead) => {
        'provider': name,
        'configured': configured,
        'registered_endpoints': 3,
        'due': 1,
        'retry_waiting': 2,
        'leased': 0,
        'dead_lettered': dead,
        'delivery_results': {
          'accepted': 12,
          'invalid_token': 1,
          'retryable_failure': 3,
        },
      };
      return {
        'generated_at': '2026-10-11T12:00:00Z',
        'delivery_window': {
          'days': 7,
          'start_date_utc': '2026-10-05',
          'end_date_utc': '2026-10-11',
        },
        'providers': [
          provider('apns', true, 0),
          provider('fcm_v1', false, 2),
        ],
      };
    }
    if (path == '/admin/metrics-credential') {
      return {'active': false, 'updated_at': null};
    }
    if (path == '/admin/accounts') {
      return _page('accounts', request, _account);
    }
    if (path == '/admin/account-invitations') {
      return _page(
        'invitations',
        request,
        _invitation,
        total: data == AdminData.many ? 4 : _total,
      );
    }
    if (path.endsWith('/sessions')) {
      return _page(
        'sessions',
        request,
        _session,
        total: data == AdminData.many ? 3 : _total,
      );
    }
    if (path == '/admin/roles') {
      return {
        'roles': [
          for (var i = 0; i < _total && i < 5; i++) _role(i),
        ],
        'two_step_available': true,
      };
    }
    if (path == '/admin/organizations') {
      return _page('organizations', request, _orgSummary);
    }
    if (path.startsWith('/admin/organizations/')) {
      return {
        ...(_orgSummary(1) as Map<String, Object?>),
        'org_id': path.split('/').last,
        'members': [
          for (var i = 0; i < 4; i++)
            {
              'user_id': uid(i + 1),
              'username': _name(i),
              'role': i == 0 ? 'owner' : 'member',
              'status': i == 2 ? 'disabled' : 'active',
              'joined_at': '2026-09-29T12:30:00Z',
              'team_ids': [if (i < 2) 't1', if (i == 0) 't2'],
            },
        ],
        'teams': [
          {'team_id': 't1', 'name': 'Database operations', 'member_count': 2},
          {'team_id': 't2', 'name': 'Support', 'member_count': 1},
        ],
        'vaults': [
          {'vault_id': uid(700), 'owner_username': _longName},
        ],
      };
    }
    if (path.endsWith('/offboarding')) {
      return {
        'account': {
          'user_id': uid(2),
          'username': _longName,
          'status': 'active',
          'active_sessions': 3,
          'active_devices': 1,
        },
        'organizations': [
          {
            'org_id': _org,
            'name': 'Operations',
            'role': 'member',
            'sole_active_owner': false,
          },
        ],
        'owned_team_vaults': [
          {
            'vault_id': uid(700),
            'org_id': _org,
            'org_name': 'Operations',
            'other_key_holders': 0,
          },
        ],
        'rotations': [
          {
            'vault_id': uid(701),
            'org_id': _org,
            'owner_username': 'cy',
            'state': 'pending',
          },
        ],
        'direct_vaults': [
          {'vault_id': uid(702), 'owner_username': 'cy', 'role': 'viewer'},
        ],
      };
    }
    if (path == '/admin/vaults') return _page('vaults', request, _vault);
    if (path == '/admin/audit') {
      return {
        'events': [for (var i = 0; i < _total && i < 6; i++) _audit(i)],
        'next_cursor': data == AdminData.many ? '995' : null,
        'has_more': data == AdminData.many,
      };
    }
    if (path == '/admin/security-policy') {
      return {
        'cli_device_login_enabled': true,
        'device_code_ttl_seconds': 600,
        'network_protection_enabled': true,
        'failure_threshold': 30,
        'ban_duration_seconds': 900,
        'failure_window_seconds': 900,
        'revision': 1,
      };
    }
    if (path == '/admin/security-policy/bans') {
      return {
        'bans': [
          for (var i = 0; i < _total && i < 3; i++)
            {
              'network': i == 1
                  ? '2001:db8:85a3:8d3:1319:8a2e:370:7348/64'
                  : '192.0.2.${i + 7}/32',
              'failures': 30,
              'blocked_until': 1893456000,
            },
        ],
        'truncated': false,
      };
    }
    if (path == '/admin/sync-policy') {
      return {
        'record_history_limit': 20,
        'default_record_history_limit': 20,
        'min_record_history_limit': 1,
        'max_record_history_limit': 200,
        'revision': 1,
        'updated_at': '2026-09-29T12:30:00Z',
      };
    }
    if (path == '/admin/jobs') {
      return {
        ..._page(
          'jobs',
          request,
          _job,
          total: data == AdminData.many ? 3 : _total,
        ),
        'supported_actions': [
          'maintenance',
          'backup',
          'restore',
          'restore_replica',
          'restore_stage_discard',
          'backup_status',
          'backup_replication',
          'backup_schedule',
        ],
      };
    }
    if (path == '/admin/backup-status') {
      return {
        'operation': 'backup',
        'last_attempt': data == AdminData.empty
            ? null
            : {
                'attempted_at': '2026-09-30T12:00:00Z',
                'result': 'succeeded',
                'migration_version': 23,
                'archive_bytes': 4096,
                'failure_category': null,
              },
      };
    }
    if (path == '/admin/backup-replication') {
      return {
        'operation': 'backup_replication',
        'configured': true,
        'pending_count': 2,
        'latest_attempt': data == AdminData.empty
            ? null
            : {
                'archive_id': uid(300),
                'state': 'succeeded',
                'attempted_at': '2026-10-04T12:00:00Z',
                'completed_at': '2026-10-04T12:01:00Z',
                'archive_bytes': 4096,
                'failure_category': null,
              },
      };
    }
    if (path == '/admin/backup-schedule') {
      return {
        'operation': 'backup_schedule',
        'backup_configured': true,
        'interval_hours': 24,
        'next_run_at': '2026-10-03T12:00:00Z',
        'last_run': {
          'run_id': uid(311),
          'scheduled_for': '2026-10-02T12:00:00Z',
          'started_at': '2026-10-02T12:00:04Z',
          'finished_at': '2026-10-02T12:00:12Z',
          'status': 'succeeded',
          'result_code': 'completed',
          'archive_bytes': 4096,
          'migration_version': 23,
        },
      };
    }
    if (path == '/admin/restore-sources') {
      return {
        'sources': [
          for (var i = 0; i < _total && i < 3; i++)
            {
              'archive_id': uid(300 + i),
              'created_at': '2026-09-30T12:00:00Z',
              'archive_bytes': 4096,
              'origin': i == 1 ? 'scheduled' : 'manual',
              'source': i == 2 ? 'replica' : 'local',
            },
        ],
        'total': _total > 3 ? 3 : _total,
      };
    }
    if (path == '/admin/workspace-agents') {
      return {
        'configured': true,
        'ssh_host': '172.30.83.2',
        'nodes': [
          for (var i = 0; i < _total && i < 2; i++)
            {
              'name': ['alpha', 'beta-with-a-long-node-name'][i],
              'enabled': i == 0,
              'revision': 1,
              'online': i == 0,
              'last_seen_seconds_ago': 4,
              'network': 'none',
              'host_ssh': true,
              'image': 'sha256:${'a' * 64}',
              'fingerprint': 'b' * 64,
            },
        ],
        'clusters': [
          if (_total > 0)
            {
              'cluster': 'lab',
              'node': 'alpha',
              'target': null,
              'phase': 'Running',
              'generation': 1,
              'port': 24001,
              'pending_cleanup': 0,
              'type': 'workspace',
            },
        ],
      };
    }
    if (path == '/admin/credential-visibility') {
      return {
        'default_mode': 'private',
        'escrow_key': null,
        'caller_wrap': null,
        'recovery_wrap': null,
        'counts': {'admin_visible': 2, 'private': 61, 'pending': 0},
      };
    }
    return null;
  }

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path.replaceFirst('/api/v1', '');
    if (path.startsWith('/admin/') || path.startsWith('/orgs')) {
      if (data == AdminData.loading) return Completer<http.Response>().future;
      if (data == AdminData.error) {
        return _json({
          'error': {'code': 'INTERNAL', 'message': 'internal error'},
        }, 500);
      }
    }
    if (request.method == 'POST' && path == '/admin/account-invitations') {
      return _json({
        'invitation': {
          'invitation_id': uid(499),
          'username': 'new.person',
          'email': 'new.person@example.test',
          'created_at': '2026-10-01T09:00:00Z',
          'expires_at': '2026-10-08T09:00:00Z',
          'token': base64Url
              .encode(List<int>.generate(32, (i) => i))
              .replaceAll('=', ''),
        },
      }, 201);
    }
    final body = request.method == 'GET' ? _get(path, request) : null;
    if (body == null) {
      return _json({
        'error': {'code': 'NOT_FOUND', 'message': 'not found'},
      }, 404);
    }
    return _json(body);
  }

  static http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

/// A console open for [role] ('root', 'admin' or 'auditor').
Future<(AppController, ClientDatabase)> adminController({
  AdminData data = AdminData.many,
  String role = 'root',
}) async {
  final sodium = await SodiumSumoInit.init();
  final database = ClientDatabase.forTesting(NativeDatabase.memory());
  final api = ApiClient(
    baseUrl: 'https://admin.example.test',
    client: MockClient(AdminFake(data).handle),
  )..accessToken = 'test-token';
  final app =
      AppController(
          sodium: sodium,
          database: database,
          secureStore: ClientSecureStore(),
        )
        ..api = api
        ..stage = ClientStage.workspace
        ..authenticatedUsernameForTesting = 'ada'
        ..instance = const InstanceInfo(
          instanceId: 'i',
          serverSpaceId: 's',
          generation: '1',
          protocolVersion: 1,
          setupRequired: false,
          capabilities: [
            'organizations',
            'organizations_v2',
            'admin_org_members_v1',
            'admin_org_invitations_v1',
            'instance_roles_v1',
            'account_email_v1',
            'workspace_agent_admin_v1',
            'credential_visibility',
          ],
        )
        ..account = AccountProfile(
          accountId: uid(1),
          deviceId: uid(600),
          accountKeyEnvelopeVersion: 1,
          accountKeyEnvelope: const {},
          policy: _policy(role),
        )
        ..identity = DeviceIdentity.create(sodium)
        ..session = AuthSession(
          accountId: uid(1),
          accessToken: 'test-token',
          expiresIn: 3600,
          refreshToken: 'test-refresh',
          deviceId: uid(600),
          vaults: const [],
        )
        ..page = WorkspacePage.admin;
  return (app, database);
}
