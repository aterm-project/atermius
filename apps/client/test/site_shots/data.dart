// The invented workspace every picture shows. Only documentation names and
// private addresses.

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/host_operating_system.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:aterm_client/terminal/session_log.dart';
import 'package:aterm_client/ui/app_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import '../ui_review/support.dart' show reviewVaultId;
import 'fakes.dart';

const account = 'ops@atermius.example';
const _origin = 'https://terminal.atermius.example';

// A certificate and fingerprint of a key made for these pictures and thrown
// away; public data.
const _fingerprint = 'SHA256:wyW+gz14lycosLlP9moGsFkyMgkHB/GsORCG7yvOgxM';
const _certificate =
    'ssh-ed25519-cert-v01@openssh.com AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAxQG9wZW5zc2guY29tAAAAIPg+uTCfiHegRK8daCV9m8v5OzfQ7dargvl3m0XqzwDJAAAAICWJVXsgZPjDnLCGKWTs18ouvCqZpSS3gNF4aqNh9MdBAAAAAAAAAAAAAAABAAAAFG9wc0BhdGVybWl1cy5leGFtcGxlAAAACgAAAAZkZXBsb3kAAAAAapYVgAAAAABu+VOAAAAAAAAAAIIAAAAVcGVybWl0LVgxMS1mb3J3YXJkaW5nAAAAAAAAABdwZXJtaXQtYWdlbnQtZm9yd2FyZGluZwAAAAAAAAAWcGVybWl0LXBvcnQtZm9yd2FyZGluZwAAAAAAAAAKcGVybWl0LXB0eQAAAAAAAAAOcGVybWl0LXVzZXItcmMAAAAAAAAAAAAAADMAAAALc3NoLWVkMjU1MTkAAAAgpOgFfxxzmDoLDqXnBAkg97aOsmpwg7Pxogk3EWrGbwIAAABTAAAAC3NzaC1lZDI1NTE5AAAAQAstFUe+T2Ugd7DUGc2dLyY6yjJrbvlqB3T1MleC7Cv4Xg6wTh/PWNgUnB154AZRYnFvuPJ1Q2vFTMfqYgfCEgo= deploy@atermius.example';

const _groups = [
  GroupRecord(id: 'g-platform', name: 'Platform'),
  GroupRecord(id: 'g-data', name: 'Data'),
  GroupRecord(id: 'g-edge', name: 'Edge'),
];

const _credentials = [
  CredentialRecord(
    id: 'c-deploy',
    name: 'Production deploy key',
    username: 'deploy',
    kind: AuthKind.privateKey,
    fingerprint: _fingerprint,
    secret: 'x',
  ),
  CredentialRecord(
    id: 'c-cert',
    name: 'Fleet user certificate',
    username: 'deploy',
    kind: AuthKind.privateKey,
    fingerprint: _fingerprint,
    certificate: _certificate,
    secret: 'x',
  ),
  CredentialRecord(
    id: 'c-db',
    name: 'Database operators',
    username: 'deploy',
    secret: 'x',
  ),
  CredentialRecord(
    id: 'c-ci',
    name: 'CI runner key',
    username: 'ci',
    kind: AuthKind.privateKey,
    fingerprint: 'SHA256:nW4rIuVbF0q2m1c8Lr7xk3TtqZy9eJpQ5sAaHd6GfUo',
    secret: 'x',
  ),
  CredentialRecord(
    id: 'c-win',
    name: 'Windows administrators',
    username: 'Administrator',
    secret: 'x',
  ),
  CredentialRecord(
    id: 'c-net',
    name: 'Network devices',
    username: 'netadmin',
    secret: 'x',
  ),
];

const _snippets = [
  SnippetRecord(
    id: 's-disk',
    title: 'Disk usage',
    body: 'df -h | sort -k5 -r | head',
    tags: ['diagnostics'],
  ),
  SnippetRecord(id: 's-status', title: 'Fleet status', body: 'status', tags: ['fleet']),
  SnippetRecord(
    id: 's-restart',
    title: 'Restart app',
    body: 'sudo systemctl restart app && systemctl status app --no-pager',
    tags: ['deploy'],
  ),
  SnippetRecord(
    id: 's-tail',
    title: 'Tail app log',
    body: 'tail -f /srv/app/shared/log/production.log',
    tags: ['logs'],
  ),
  SnippetRecord(
    id: 's-load',
    title: 'Busiest processes',
    body: 'ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -12',
    tags: ['diagnostics'],
  ),
  SnippetRecord(
    id: 's-tls',
    title: 'Certificate expiry',
    body: 'sudo openssl x509 -enddate -noout -in /etc/ssl/certs/app.pem',
    tags: ['security'],
  ),
];

HostOperatingSystem _system(String id, String name) => HostOperatingSystem(
  family: id == 'windows'
      ? HostOperatingSystemFamily.windows
      : HostOperatingSystemFamily.linux,
  displayName: name,
  distributionId: id == 'windows' ? null : id,
  detectedAt: DateTime.utc(2026, 11, 20, 8),
);

final _debian = _system('debian', 'Debian GNU/Linux 12');
final _ubuntu = _system('ubuntu', 'Ubuntu 24.04 LTS');

/// The hosts, in the order the home page shows them.
final hosts = () {
  var minutes = 0;
  HostRecord host(
    String name,
    String ip,
    String group,
    HostOperatingSystem system,
    List<String> tags, {
    String credential = 'c-deploy',
    bool favorite = false,
    List<SshPortForwardProfile> forwards = const [],
  }) => HostRecord(
    id: name,
    name: name,
    address: '10.88.20.$ip',
    username: 'deploy',
    groupId: group,
    credentialId: credential,
    tags: tags,
    isFavorite: favorite,
    portForwardProfiles: forwards,
    lastConnected: DateTime.now().subtract(Duration(minutes: minutes += 7)),
  ).copyWithDetectedOperatingSystem(system);

  return [
    host('edge-fra-01', '11', 'g-edge', _debian, ['production', 'edge'], favorite: true, forwards: const [
      SshPortForwardProfile(
        id: 'socks',
        name: 'Private network proxy',
        type: SshPortForwardType.dynamic,
        bindAddress: '127.0.0.1',
        bindPort: 1080,
      ),
    ]),
    host('db-primary', '21', 'g-data', _ubuntu, ['production', 'postgres'], credential: 'c-db', favorite: true, forwards: const [
      SshPortForwardProfile(
        id: 'pg',
        name: 'PostgreSQL',
        type: SshPortForwardType.local,
        bindAddress: '127.0.0.1',
        bindPort: 15432,
        destinationAddress: '127.0.0.1',
        destinationPort: 5432,
      ),
    ]),
    host('edge-ams-02', '12', 'g-edge', _debian, ['production', 'edge']),
    host('edge-sgp-03', '13', 'g-edge', _debian, ['production', 'edge']),
    host('vpn-gateway', '35', 'g-edge', _system('openwrt', 'OpenWrt 23.05'), ['wireguard'], credential: 'c-net'),
    host('monitoring', '34', 'g-platform', _ubuntu, ['metrics'], forwards: const [
      SshPortForwardProfile(
        id: 'grafana',
        name: 'Grafana',
        type: SshPortForwardType.local,
        bindAddress: '127.0.0.1',
        bindPort: 13000,
        destinationAddress: '127.0.0.1',
        destinationPort: 3000,
      ),
      SshPortForwardProfile(
        id: 'prom',
        name: 'Prometheus',
        type: SshPortForwardType.local,
        bindAddress: '127.0.0.1',
        bindPort: 19090,
        destinationAddress: '127.0.0.1',
        destinationPort: 9090,
      ),
    ]),
    host('staging-web', '33', 'g-platform', _system('arch', 'Arch Linux'), ['staging'], forwards: const [
      SshPortForwardProfile(
        id: 'hook',
        name: 'Webhook preview',
        type: SshPortForwardType.remote,
        bindAddress: '127.0.0.1',
        bindPort: 9000,
        destinationAddress: 'localhost',
        destinationPort: 8080,
      ),
    ]),
    host('k8s-control', '32', 'g-platform', _system('fedora', 'Fedora Linux 41'), ['kubernetes']),
    host('build-runner', '31', 'g-platform', _system('rocky', 'Rocky Linux 9'), ['ci'], credential: 'c-ci'),
    host('cache-redis-01', '23', 'g-data', _system('alpine', 'Alpine Linux 3.20'), ['production', 'redis'], credential: 'c-db'),
    host('db-replica-01', '22', 'g-data', _ubuntu, ['production', 'postgres'], credential: 'c-db'),
    HostRecord(
      id: 'win-reports',
      name: 'win-reports',
      address: '10.88.20.41',
      protocol: HostProtocol.rdp,
      username: 'Administrator',
      groupId: 'g-data',
      tags: const ['reporting'],
      lastConnected: DateTime.now().subtract(const Duration(hours: 3)),
    ).copyWithDetectedOperatingSystem(_system('windows', 'Windows Server 2025')),
  ];
}();

/// A host that only answers through a jump host, for that picture.
final legacyDb = const HostRecord(
  id: 'legacy-db',
  name: 'legacy-db',
  address: '10.88.40.7',
  username: 'deploy',
  groupId: 'g-data',
  credentialId: 'c-db',
).copyWithDetectedOperatingSystem(_system('centos', 'CentOS Linux 7'));

HostRecord host(String name) => hosts.firstWhere((h) => h.name == name);

/// The controller of the pictured workspace: its Vault is called
/// "Production" and its connection journal is [journal].
class ShotController extends AppController {
  ShotController({
    required super.sodium,
    required super.database,
    required super.secureStore,
    super.sshConnectorWithCancellationForTesting,
  });

  SessionLogBook? journal;

  @override
  SessionLogBook get sessionLogs => journal ?? super.sessionLogs;

  @override
  String get currentVaultName => 'Production';

  // Pages that edit records want an open vault; there is no repository here.
  final _scope = Object();

  @override
  Object? get recordWriteScope => _scope;
}

class Workspace {
  Workspace._(this.app, this.database);

  final ShotController app;
  final ClientDatabase database;
  final connections = <ShotSsh>[];

  /// The next connection asked for fails with this.
  Object? refuse;

  static Future<Workspace> create() async {
    final sodium = await SodiumSumoInit.init();
    final database = ClientDatabase.forTesting(NativeDatabase.memory());
    final identity = DeviceIdentity.create(sodium);
    late Workspace workspace;
    const vault = VaultDescriptor(
      id: reviewVaultId,
      role: 'owner',
      activeKeyEpoch: '1',
      membershipVersion: '1',
    );
    final app =
        ShotController(
            sodium: sodium,
            database: database,
            secureStore: ClientSecureStore(),
            sshConnectorWithCancellationForTesting:
                ({
                  required host,
                  required credential,
                  required verifyHostKey,
                  required jumpHops,
                  required cancellation,
                  required onUserInfoRequest,
                }) async {
                  final refuse = workspace.refuse;
                  if (refuse != null) throw refuse;
                  final connection = ShotSsh();
                  workspace.connections.add(connection);
                  return connection;
                },
          )
          ..api = (ApiClient(baseUrl: _origin, client: shotServer())
            ..accessToken = 'shot')
          ..serverUrl = _origin
          ..instance = const InstanceInfo(
            instanceId: 'i',
            serverSpaceId: 's',
            generation: '1',
            protocolVersion: 1,
            setupRequired: false,
            capabilities: [
              'sync_v1',
              'team_vaults',
              'organizations',
              'organizations_v2',
              'instance_roles_v1',
              'workspace_agent_admin_v1',
              'device_code_login',
              'record_history',
            ],
          )
          ..account = AccountProfile(
            accountId: '30000000-0000-4000-8000-000000000001',
            deviceId: identity.deviceId,
            accountKeyEnvelopeVersion: 1,
            accountKeyEnvelope: const {},
            policy: const {
              'instance_admin': true,
              'instance_role': 'root',
              'instance_capabilities': [
                'root',
                'accounts.read',
                'accounts.write',
                'audit.read',
                'organizations.read',
                'organizations.write',
                'overview.read',
                'roles.write',
                'vaults.quota',
                'vaults.read',
              ],
            },
          )
          ..authenticatedUsernameForTesting = account
          ..identity = identity
          ..session = AuthSession(
            accountId: '30000000-0000-4000-8000-000000000001',
            accessToken: 'shot',
            expiresIn: 3600,
            refreshToken: 'shot',
            deviceId: identity.deviceId,
            vaults: const [],
          )
          ..stage = ClientStage.workspace
          ..page = WorkspacePage.hosts
          ..activeVault = vault
          ..vaults.add(vault)
          ..syncStatus = 'idle'
          ..lastSuccessfulSyncAt = DateTime.now()
          ..groups.addAll(_groups)
          ..credentials.addAll(_credentials)
          ..snippets.addAll(_snippets)
          ..hosts.addAll(hosts);
    return workspace = Workspace._(app, database);
  }

  Widget shell() => AppShell(controller: app);

  /// Opens a connected SSH tab of [host] showing [output].
  Future<String> connect(
    WidgetTester tester,
    HostRecord host, [
    String output = '',
  ]) async {
    await tester.runAsync(() async {
      await app.openTerminalTab(host);
      // The tab listens to the output a moment after it has opened.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    final id = app.activeTerminalTabId!;
    await print(tester, output);
    return id;
  }

  /// Prints [output] in the newest terminal. The client writes it in batches
  /// on a timer of the real clock.
  Future<void> print(WidgetTester tester, String output) =>
      tester.runAsync(() async {
        connections.last.emit(output);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => app.disconnectAllTerminalTabs());
    // Timers of notices and polls still on the test's clock.
    await tester.pump(const Duration(seconds: 30));
    app.dispose();
    await tester.runAsync(database.close);
  }
}
