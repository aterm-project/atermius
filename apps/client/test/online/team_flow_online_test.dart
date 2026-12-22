// Online acceptance of organizations and team Vaults with the REAL
// AppController against an ALREADY DEPLOYED instance. It starts nothing.
//
// Run with two dedicated test accounts that own no Hosts (no MFA; the owner
// account must be allowed to create organizations):
//
//   ATERMIUS_ONLINE_URL=https://... \
//   ATERMIUS_ONLINE_ACCOUNTS_FILE=/private/path/accounts.json \
//   flutter test test/online/team_flow_online_test.dart
//
// For an instance with its own certificate also set ATERMIUS_ONLINE_CA_FILE to
// that certificate (PEM).
//
// accounts.json (chmod 600):
//   {"owner":{"username":"..","password":".."},
//    "member":{"username":"..","password":".."}}
//
// It signs both in as new devices, creates only `acceptance-<random>` objects
// and synthetic Hosts, and removes them and revokes its two devices also when
// a step fails. The deleted Vault stays in its deletion grace period, empty.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/cloud/cloud_access_crypto.dart';
import 'package:aterm_client/cloud/host_activity.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/cloud_ssh.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';

import 'online_support.dart';

/// What this run created, and therefore may remove.
class Created {
  String? orgId;
  String? teamId;
  String? vaultId;
  String? memberId;
  bool keyDelivered = false;
}

/// The signed-in account must not own anything with Hosts in it.
Future<void> requireNoHosts(Device device) async {
  final app = device.app;
  final previous = app.activeVault?.id;
  final owned = [
    for (final vault in app.vaults)
      if (vault.role == 'owner') vault.id,
  ];
  for (final vaultId in owned) {
    await openVault(app, vaultId);
    check(
      app.hosts.isEmpty,
      'refusing to run: a test account owns a Vault that has Hosts',
    );
  }
  if (previous != null) await app.selectVault(previous);
  await idle(app);
}

HostRecord syntheticHost(String name, int last) => HostRecord(
  id: const Uuid().v4(),
  name: name,
  address: '192.0.2.$last',
  port: 22,
  protocol: HostProtocol.ssh,
  username: 'acceptance',
  login: const HostLogin(
    kind: AuthKind.password,
    password: 'synthetic-not-a-secret',
  ),
);

Future<List<String>> listedVaultIds(Device device) async {
  final answer = await device.app.api!.get('/api/v1/vaults');
  return [
    for (final vault in answer['vaults'] as List)
      (vault as Map)['vault_id'] as String,
  ];
}

Future<void> saveInVault(Device device, String vaultId, HostRecord host) async {
  final previous = device.app.activeVault!.id;
  await openVault(device.app, vaultId);
  await device.app.saveHost(host);
  await openVault(device.app, vaultId);
  check(device.app.pendingCount == 0, 'a Host was not synchronized');
  await device.app.selectVault(previous);
  await idle(device.app);
}

Future<void> until(bool Function() done, String what) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  check(done(), what);
}

/// The owner runs a server session on [target] (address, port, username and
/// password of a login made for this test); the member joins it, types, loses
/// the keyboard and is removed. The session is ended in any case.
Future<void> shareServerSession(
  Device owner,
  Device member,
  String vaultId,
  HostRecord host,
  Map<dynamic, dynamic> target,
) async {
  final starts = CloudSshApi(owner.app.api!, vaultId);
  final joins = CloudSshApi(member.app.api!, vaultId);
  final address = HostRecord(
    id: host.id,
    name: host.name,
    address: target['address'] as String,
    port: target['port'] as int,
    protocol: HostProtocol.ssh,
    username: target['username'] as String,
  );
  final probe = await starts.probe(address);
  final id = const Uuid().v4();
  await starts.start(
    id: id,
    host: address,
    credential: CredentialRecord(
      id: const Uuid().v4(),
      name: 'acceptance',
      kind: AuthKind.password,
      username: address.username,
      secret: target['password'] as String,
    ),
    fingerprint: probe['fingerprint'] as String,
    windowName: 'acceptance',
  );
  CloudSshAttachment? starter;
  CloudSshAttachment? guest;
  try {
    final mine = starter = await starts.attach(
      id,
      onResize: (_, _) {},
      collaboration: true,
    );
    final ownerScreen = StringBuffer();
    mine.output.listen(ownerScreen.write);
    final open = await joins.joinable();
    check(
      open.length == 1 && open.single.sessionId == id,
      'the member does not see the session',
    );

    final request = await joins.requestJoin(id);
    check(
      await joins.joinStatus(id, request.id) == CloudSshJoinStatus.pending,
      'a request was answered by nobody',
    );
    await until(
      () => mine.roster.value?.requests.length == 1,
      'the owner is not asked',
    );
    mine.decide(mine.roster.value!.requests.single.id, allow: true);
    var status = CloudSshJoinStatus.pending;
    for (var i = 0; i < 50 && status == CloudSshJoinStatus.pending; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      status = await joins.joinStatus(id, request.id);
    }
    check(status == CloudSshJoinStatus.approved, 'the approval did not arrive');
    final theirs = guest = await joins.attach(
      id,
      onResize: (_, _) {},
      collaboration: true,
    );
    final memberScreen = StringBuffer();
    theirs.output.listen(memberScreen.write);
    await until(
      () => mine.roster.value?.participants.length == 2,
      'the owner does not see the member in the session',
    );
    await until(
      () => theirs.roster.value != null && !theirs.roster.value!.youControl,
      'a guest starts with the keyboard',
    );

    // The answer differs from what is typed, so an echo proves nothing.
    mine.input('echo owner-\$((40+2))\n');
    await until(
      () =>
          '$ownerScreen'.contains('owner-42') &&
          '$memberScreen'.contains('owner-42'),
      'the member does not see what the owner runs',
    );
    theirs.requestControl();
    await until(
      () => mine.roster.value!.requests.any((r) => r.wantsControl),
      'the owner is not asked for the keyboard',
    );
    mine.decide(
      mine.roster.value!.requests.firstWhere((r) => r.wantsControl).id,
      allow: true,
    );
    await until(
      () => theirs.roster.value!.youControl,
      'the member did not get the keyboard',
    );
    theirs.input('echo member-\$((40+3))\n');
    await until(
      () =>
          '$ownerScreen'.contains('member-43') &&
          '$memberScreen'.contains('member-43'),
      'what the member types does not run',
    );
    mine.input('echo back-\$((40+4))\n');
    await until(
      () =>
          '$ownerScreen'.contains('back-44') &&
          !theirs.roster.value!.youControl,
      'typing does not take the keyboard back',
    );
    mine.removeGuest(member.accountId);
    await until(() => theirs.removed, 'the removed member is still inside');
  } finally {
    await guest?.close();
    await starter?.close();
    await starts.stop(id);
  }
}

/// Removes what [created] names, step by step: a failed step is recorded and
/// the rest still runs. Returns the failed steps.
Future<List<String>> removeCreated(
  Created created,
  Device? owner,
  Device? member,
  String name,
) async {
  final failures = <String>[];
  Future<void> step(String what, Future<void> Function() run) async {
    try {
      await run();
    } catch (error) {
      failures.add('$what (${safeError(error)})');
    }
  }

  if (owner != null && owner.app.authenticated) {
    final api = owner.service.api;
    final app = owner.app;
    // A Vault whose creation failed half way is found by this run's own name.
    final vaultId =
        created.vaultId ??
        app.vaults
            .where((v) => v.role == 'owner' && app.vaultNameFor(v.id) == name)
            .map((v) => v.id)
            .firstOrNull;
    final personal = app.vaults
        .where((v) => v.role == 'owner' && v.id != vaultId)
        .map((v) => v.id)
        .firstOrNull;
    if (vaultId != null) {
      if (created.keyDelivered) {
        await step('rotate the member out of the Vault', () async {
          await owner.service.removeMember(
            vaultId: vaultId,
            userId: created.memberId!,
          );
          await idle(app);
        });
      }
      await step('delete the synthetic Hosts', () async {
        await openVault(app, vaultId);
        for (final host in List.of(app.hosts)) {
          await app.deleteHost(host);
        }
        await openVault(app, vaultId);
        check(app.pendingCount == 0, 'deletions were not synchronized');
      });
      await step('detach the Vault', () async {
        try {
          await api.detachVault(vaultId);
        } on ApiException catch (error) {
          if (error.statusCode != 404) rethrow;
        }
      });
      await step('delete the Vault', () async {
        if (personal != null) await app.selectVault(personal);
        await idle(app);
        await app.scheduleVaultDeletion(
          vaultId: vaultId,
          username: owner.credentials.username,
          password: owner.credentials.password,
        );
      });
    }
    final orgId = created.orgId;
    if (orgId != null) {
      if (created.teamId case final teamId?) {
        await step('delete the team', () async {
          await api.deleteTeam(orgId, teamId);
        });
      }
      if (created.memberId case final memberId?) {
        await step('remove the organization member', () async {
          try {
            await api.removeMember(orgId, memberId);
          } on ApiException catch (error) {
            if (error.statusCode != 404) rethrow;
          }
        });
      }
      await step('delete the organization', () async {
        await api.deleteOrg(orgId);
      });
    }
  }
  if (created.orgId != null && !(owner?.app.authenticated ?? false)) {
    failures.add('the owner session ended; remove the objects by hand');
  }
  for (final (label, device) in [('member', member), ('owner', owner)]) {
    if (device != null) {
      await step('revoke the $label test device', device.revokeSelf);
    }
  }
  return failures;
}

void main() {
  final url = Platform.environment['ATERMIUS_ONLINE_URL'] ?? '';
  final accountsFile =
      Platform.environment['ATERMIUS_ONLINE_ACCOUNTS_FILE'] ?? '';
  if (url.isEmpty || accountsFile.isEmpty) {
    test(
      'team flow on a deployed instance',
      () {},
      skip:
          'set ATERMIUS_ONLINE_URL and ATERMIUS_ONLINE_ACCOUNTS_FILE to run '
          'against a deployed instance',
    );
    return;
  }

  test('team flow on a deployed instance', () async {
    final savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = savedDebugPrint);

    final random = Random.secure();
    final name =
        'acceptance-${List.generate(10, (_) => random.nextInt(16).toRadixString(16)).join()}';
    final created = Created();
    Device? owner;
    Device? member;
    addTearDown(
      () => quietly(() async {
        final failures = await removeCreated(created, owner, member, name);
        check(
          failures.isEmpty,
          'cleanup of $name is incomplete: ${failures.join('; ')}',
        );
      }),
    );

    await quietly(() async {
      var stage = 'read the accounts';
      try {
        final accounts = readAccounts(accountsFile);
        final ca = Platform.environment['ATERMIUS_ONLINE_CA_FILE'] ?? '';
        if (ca.isNotEmpty) trustCertificate(ca);
        FlutterSecureStorage.setMockInitialValues({});
        final sodium = await SodiumSumoInit.init();

        stage = 'sign in as new devices';
        final o = owner = Device(sodium, accounts.owner, 'owner.');
        await o.signIn(url);
        final m = member = Device(sodium, accounts.member, 'member.');
        await m.signIn(url);
        check(o.accountId != m.accountId, 'both sign-ins are one account');
        check(
          o.service.organizationsAvailable,
          'the instance has no organizations',
        );
        final v2 = o.service.organizationsV2Available;

        stage = 'check that both accounts are disposable';
        await requireNoHosts(o);
        await requireNoHosts(m);
        final ownerPersonal = o.app.activeVault!.id;

        stage = 'create the organization and join the member';
        final orgId = (await o.service.api.createOrg(name))['org_id'] as String;
        created.orgId = orgId;
        final invitation = await o.service.api.createInvitation(
          orgId,
          role: 'member',
          username: m.credentials.username,
          expiresInSeconds: 900,
        );
        final token = invitation['token'] as String;
        check(
          (await m.service.api.inspectInvitation(token))['org_id'] == orgId,
          'the invitation shows another organization',
        );
        created.memberId = m.accountId;
        await m.service.api.acceptInvitation(token);
        await m.service.publishDeviceCard();

        stage = 'create the team';
        final team = await o.service.api.createTeam(orgId, name);
        final teamId = team['team_id'] as String;
        created.teamId = teamId;
        final members = await o.service.api.setTeamMembers(orgId, teamId, [
          m.accountId,
        ], team['revision'] as int);

        stage = 'create the team Vault and grant the team';
        final vaultId = await o.service.createTeamVault(
          name: name,
          orgId: orgId,
          grants: [(type: 'team', id: teamId, role: 'editor')],
        );
        created.vaultId = vaultId;
        final first = syntheticHost('$name-owner', 10);
        await saveInVault(o, vaultId, first);
        check(
          !(await listedVaultIds(m)).contains(vaultId),
          'a grant alone gave the member the Vault',
        );

        stage = 'check the fingerprint and deliver the key';
        final distribution = await o.service.api.keyDistribution(vaultId);
        final pending = (distribution['pending_additions'] as List)
            .cast<Map>()
            .where((p) => p['user_id'] == m.accountId)
            .toList();
        check(pending.length == 1, 'the member is not waiting for the key');
        final cards = (pending.single['device_cards'] as List)
            .cast<Map>()
            .where((c) => c['device_id'] == m.app.identity!.deviceId)
            .toList();
        check(cards.length == 1, 'the new member device has no card');
        final card = Map<String, dynamic>.from(cards.single['card'] as Map);
        check(
          o.service.cardFingerprint(card) ==
              deviceKeyFingerprint(m.app.identity!.encryption.publicKey),
          'the fingerprint does not match the member device',
        );
        if (v2) {
          final status = await o.service.api.keyStatus();
          check(
            (status['owner_actions'] as List).cast<Map>().any(
              (a) =>
                  a['vault_id'] == vaultId &&
                  (a['waiting_for_owner'] as int) > 0,
            ),
            'key status does not show the waiting member',
          );
        }
        await o.service.deliverKey(
          vaultId: vaultId,
          card: card,
          role: 'editor',
        );
        created.keyDelivered = true;
        await idle(o.app);

        stage = 'receive the key and read the Host';
        if (v2) {
          check(
            ((await m.service.api.keyStatus())['pending_deliveries'] as int) >
                0,
            'key status does not show the delivery',
          );
        }
        final memberPersonal = m.app.activeVault!.id;
        check(
          await m.service.acceptDeliveries() == 1,
          'the delivery was not accepted',
        );
        await idle(m.app);
        check(
          m.app.activeVault?.id == memberPersonal,
          'receiving a key changed the selected Vault',
        );
        await openVault(m.app, vaultId);
        check(
          m.app.hosts.any(
            (h) => h.id == first.id && h.address == first.address,
          ),
          'the member cannot read the Host',
        );
        await m.app.selectVault(memberPersonal);
        await idle(m.app);

        stage = 'add a Host as editor';
        final second = syntheticHost('$name-member', 11);
        await saveInVault(m, vaultId, second);
        await openVault(o.app, vaultId);
        check(
          o.app.hosts.any((h) => h.id == second.id),
          'the owner does not see the Host added by the member',
        );

        final activity = o.app.hostActivity;
        final hasActivity = o.app.instance!.capabilities.contains(
          hostActivityCapability,
        );
        if (hasActivity) {
          stage = 'show who is using a Host';
          final connection = {
            'connection_id': const Uuid().v4(),
            'host_id': second.id,
            'via': 'direct',
            'started_at': DateTime.now().toUtc().toIso8601String(),
          };
          final path = '/api/v1/vaults/$vaultId/host-activity';
          await m.app.api!.put(path, {
            'client_id': const Uuid().v4(),
            'connections': [connection],
          });
          // Another window of the same login has nothing open, and says so.
          await m.app.api!.put(path, {
            'client_id': const Uuid().v4(),
            'connections': const <Object>[],
          });
          await activity.refresh(vaultId);
          check(activity.available, 'host activity is not shown');
          final using = activity.othersOn(second.id);
          check(
            using.length == 1 &&
                using.single.userId == m.accountId &&
                activity.othersOn(first.id).isEmpty,
            'the owner does not see who is connected',
          );

          stage = 'mark a Host as under maintenance';
          await activity.setMaintenance(
            second.id,
            DateTime.now().add(const Duration(hours: 1)),
            note: name,
          );
          await openVault(m.app, vaultId);
          await m.app.hostActivity.refresh(vaultId);
          final mark = m.app.hostActivity.maintenanceOn(second.id);
          check(
            mark != null &&
                mark.note == name &&
                mark.setBy == o.credentials.username,
            'the member does not see the maintenance mark',
          );
          await m.app.hostActivity.clearMaintenance(second.id);
          await activity.refresh(vaultId);
          check(
            activity.maintenanceOn(second.id) == null,
            'a cleared mark is still shown',
          );
          await m.app.selectVault(memberPersonal);
          await idle(m.app);
        }
        await o.app.selectVault(ownerPersonal);
        await idle(o.app);

        final target = Platform.environment['ATERMIUS_ONLINE_SSH_FILE'] ?? '';
        if (target.isNotEmpty) {
          stage = 'share a server session';
          check(
            o.app.instance!.capabilities.contains(cloudSshJoinCapability),
            'the instance has no server sessions to join',
          );
          await shareServerSession(
            o,
            m,
            vaultId,
            first,
            jsonDecode(File(target).readAsStringSync()) as Map,
          );
        }

        stage = 'remove the member from the team';
        await o.service.api.setTeamMembers(
          orgId,
          teamId,
          const [],
          members['revision'] as int,
        );
        check(
          !(await listedVaultIds(m)).contains(vaultId),
          'the removed member still lists the Vault',
        );
        var refused = false;
        try {
          await m.app.api!.get('/api/v1/vaults/$vaultId/membership');
        } on ApiException catch (error) {
          refused = error.statusCode == 403 || error.statusCode == 404;
        }
        check(refused, 'the removed member can still read the Vault');
        if (hasActivity) {
          await openVault(o.app, vaultId);
          await activity.refresh(vaultId);
          check(
            activity.othersOn(second.id).isEmpty,
            'the removed member is still shown as connected',
          );
          await o.app.selectVault(ownerPersonal);
          await idle(o.app);
        }
        final after = await o.service.api.keyDistribution(vaultId);
        check(
          (after['pending_removals'] as List).cast<Map>().any(
            (r) => r['user_id'] == m.accountId,
          ),
          'the owner is not asked to rotate the key',
        );

        if (v2) {
          stage = 'read the activity log';
          final log = await o.service.api.orgAudit(orgId, limit: 100);
          final actions = {
            for (final event in log['events'] as List) (event as Map)['action'],
          };
          check(
            actions.containsAll(const [
              'org.created',
              'org.invitation_accepted',
              'team.created',
              'org.vault_attached',
              'org.grant_set',
              'team.members_replaced',
            ]),
            'the activity log is missing events',
          );
        }
      } catch (error) {
        throw AcceptanceFailure('failed to $stage: ${safeError(error)}');
      }
    });
  }, timeout: const Timeout(Duration(minutes: 10)));
}
