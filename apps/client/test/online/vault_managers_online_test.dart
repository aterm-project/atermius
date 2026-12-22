// Online acceptance of Vault managers, succession and the list of credentials
// to replace with the REAL AppController against an ALREADY DEPLOYED instance.
// It starts nothing. Same environment variables and accounts file as
// team_flow_online_test.dart; the owner account must also be a root
// administrator (ATERMIUS_ADMIN_USERNAMES).
//
// The member account owns the Vault, the owner account becomes its manager and
// a third account is an ordinary member. The third account is made on the
// first run, by an account invitation, and kept in the accounts file
// ("viewer"). The member's account is disabled for a moment: enabling it again
// is the first step of the clean-up.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ui/cloud_access/credential_replacement_panel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'online_support.dart';

String _random(int bytes) {
  final random = Random.secure();
  return base64UrlEncode([for (var i = 0; i < bytes; i++) random.nextInt(256)])
      .replaceAll('=', '');
}

/// The third account, made with an invitation of [root] when the file has none.
Future<Credentials> thirdAccount(
  SodiumSumo sodium,
  String url,
  String path,
  Device root,
) async {
  final file = File(path);
  final json = Map<String, dynamic>.from(
    jsonDecode(file.readAsStringSync()) as Map,
  );
  if (json['viewer'] case final Map saved) {
    return (
      username: saved['username'] as String,
      password: saved['password'] as String,
    );
  }
  final credentials = (
    username: root.credentials.username.replaceFirst('owner', 'viewer'),
    password: _random(24),
  );
  check(
    credentials.username != root.credentials.username,
    'the owner account name gives no name for a third account',
  );
  final invitation = await root.app.api!.createAdminAccountInvitation(
    username: credentials.username,
    expiresInSeconds: 600,
  );
  json['viewer'] = {
    'username': credentials.username,
    'password': credentials.password,
  };
  // Written first: an account whose password is lost could not be removed.
  file.writeAsStringSync(jsonEncode(json), flush: true);
  final device = Device(sodium, credentials, 'new-account.');
  await device.app.configureServer(url);
  await device.app.register(
    username: credentials.username,
    password: credentials.password,
    instanceInvitationToken: invitation.token,
    deviceName: 'Acceptance',
  );
  check(device.app.authenticated, 'the third account could not be made');
  await idle(device.app);
  await device.revokeSelf();
  return credentials;
}

Future<void> _reload(AppController app) async {
  await retryLostConnection(app.refreshVaultMemberships);
  await idle(app);
}

void main() {
  final url = Platform.environment['ATERMIUS_ONLINE_URL'] ?? '';
  final accountsFile =
      Platform.environment['ATERMIUS_ONLINE_ACCOUNTS_FILE'] ?? '';
  if (url.isEmpty || accountsFile.isEmpty) {
    test(
      'Vault managers on a deployed instance',
      () {},
      skip:
          'set ATERMIUS_ONLINE_URL and ATERMIUS_ONLINE_ACCOUNTS_FILE to run '
          'against a deployed instance',
    );
    return;
  }

  test('Vault managers on a deployed instance', () async {
    final savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = savedDebugPrint);

    final name = 'acceptance-${_random(6)}';
    Device? manager;
    Device? owner;
    Device? viewer;
    String? vaultId;
    String? ownerId;
    String? rootVerifier;
    var disabled = false;

    Future<void> setOwnerStatus(String status) async {
      await retryLostConnection(
        () => manager!.app.api!.put('/api/v1/admin/accounts/$ownerId/status', {
          'status': status,
          'login_verifier': rootVerifier!,
        }),
      );
      disabled = status == 'disabled';
    }

    addTearDown(
      () => quietly(() async {
        final failures = <String>[];
        Future<void> step(String what, Future<void> Function() run) async {
          try {
            await run();
          } catch (error) {
            failures.add('$what (${safeError(error)})');
          }
        }

        if (disabled) {
          await step('enable the member account', () async {
            await setOwnerStatus('active');
          });
        }
        final id = vaultId;
        if (id != null) {
          final holder = [manager, owner].nonNulls.where(
            (device) => device.app.vaults.any(
              (vault) => vault.id == id && vault.role == 'owner',
            ),
          );
          if (holder.isEmpty) {
            failures.add('nobody can delete the Vault; remove it by hand');
          } else {
            final app = holder.first.app;
            await step('delete the synthetic Hosts', () async {
              await openVault(app, id);
              for (final host in List.of(app.hosts)) {
                await app.deleteHost(host);
              }
              await openVault(app, id);
              check(app.pendingCount == 0, 'deletions were not synchronized');
            });
            await step('delete the Vault', () async {
              await app.selectVault(
                app.vaults.firstWhere((v) => v.id != id).id,
              );
              await idle(app);
              await app.scheduleVaultDeletion(
                vaultId: id,
                username: holder.first.credentials.username,
                password: holder.first.credentials.password,
              );
            });
          }
        }
        for (final device in [viewer, owner, manager]) {
          if (device == null || !device.app.authenticated) continue;
          await step('revoke a test device', device.revokeSelf);
        }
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
        final a = manager = Device(sodium, accounts.owner, 'manager.');
        await a.signIn(url);
        check(a.app.vaultManagersAvailable, 'the instance has no managers');
        rootVerifier = await loginVerifier(a);
        final third = await thirdAccount(sodium, url, accountsFile, a);
        final o = owner = Device(sodium, accounts.member, 'owner.');
        await o.signIn(url);
        ownerId = o.accountId;
        final v = viewer = Device(sodium, third, 'viewer.');
        await v.signIn(url);
        for (final device in [a, o, v]) {
          await requireNoHosts(device);
          // An older session of a test account would count as a device that
          // has not been updated.
          for (final other in await device.app.api!.devices()) {
            if (other['device_id'] != device.app.identity!.deviceId &&
                other['status'] == 'active') {
              await device.app.api!.revokeDevice(other['device_id'] as String);
            }
          }
        }
        final personal = {
          for (final device in [a, o, v]) device: device.app.activeVault!.id,
        };

        stage = 'create the Vault and add both people';
        await whenListed(o.app, () => o.app.createVault(name));
        await idle(o.app);
        final id = vaultId = o.app.vaults
            .singleWhere((vault) => o.app.vaultNameFor(vault.id) == name)
            .id;
        final host = syntheticHost('$name-host', 20);
        await saveInVault(o, id, host);
        await openVault(o.app, id);
        for (final (device, role) in [(a, 'editor'), (v, 'viewer')]) {
          final invitation = await o.app.createVaultInvitation(
            recipient: o.app.verifyVaultShareRequest(
              device.app.crypto.createVaultShareRequest(
                accountId: device.accountId,
                instanceId: device.app.instance!.instanceId,
                identity: device.app.identity!,
                name: 'Acceptance',
              ),
            ),
            role: role,
          );
          await idle(o.app);
          await device.app.acceptVaultInvitation(invitation['token'] as String);
          await idle(device.app);
          await openVault(device.app, id);
          check(
            device.app.hosts.any((h) => h.id == host.id),
            'a new member cannot read the Host',
          );
        }

        stage = 'an editor may not manage members';
        check(
          !a.app.canManageVaultMembers(a.app.activeVault),
          'an editor is offered member management',
        );

        stage = 'appoint a manager';
        await _reload(o.app);
        await openVault(o.app, id);
        await o.app.setVaultManager(a.accountId, true);
        await idle(o.app);
        for (final device in [o, a, v]) {
          await _reload(device.app);
          check(
            device.app.isVaultManager(id, a.accountId),
            'a member does not see the manager',
          );
        }
        await openVault(a.app, id);
        check(
          a.app.isActingVaultManager(a.app.activeVault),
          'the manager may not act',
        );
        check(
          !(await a.app.loadVaultManagers(id)).canSucceed,
          'a manager may take over from an active owner',
        );

        stage = 'the manager changes a role, everyone reads on';
        await a.app.changeVaultMemberRole(userId: v.accountId, role: 'editor');
        await idle(a.app);
        for (final device in [o, v]) {
          await _reload(device.app);
          await openVault(device.app, id);
          check(
            device.app.activeVault!.activeKeyEpoch == '2' &&
                device.app.hosts.any((h) => h.id == host.id),
            'the new key of the manager was not taken',
          );
        }
        final later = syntheticHost('$name-later', 21);
        await whenListed(v.app, () => v.app.saveHost(later));
        await openVault(v.app, id);
        await openVault(o.app, id);
        check(
          o.app.hosts.any((h) => h.id == later.id),
          'the owner cannot read what was written with the new key',
        );
        check(
          v.app.vaultSuccessions(id).isEmpty,
          'a succession is reported without one',
        );

        stage = 'take over from the disabled owner';
        await setOwnerStatus('disabled');
        check(
          (await a.app.loadVaultManagers(id)).canSucceed,
          'the manager may not take over',
        );
        await openVault(a.app, id);
        await a.app.takeOverVault();
        await idle(a.app);
        check(a.app.activeVault!.role == 'owner', 'the manager is not owner');
        await _reload(v.app);
        await openVault(v.app, id);
        final told = v.app.vaultSuccessions(id);
        check(
          told.length == 1 &&
              told.single.fromUserId == ownerId &&
              told.single.toUserId == a.accountId &&
              v.app.hosts.length == 2,
          'the other member does not see the succession',
        );

        stage = 'the former owner has lost the Vault';
        await setOwnerStatus('active');
        final back = owner = Device(sodium, accounts.member, 'back.');
        await back.signIn(url);
        check(
          !back.app.vaults.any((vault) => vault.id == id),
          'the former owner still has the Vault',
        );

        stage = 'list the credentials to replace';
        Future<({int open, int changed})> toReplace() async {
          final list = await loadCredentialReplacements(
            a.app,
            userId: ownerId!,
            knownVaultIds: {id},
          );
          check(
            list.unopenedVaults == 0 && list.unreadableRecords == 0,
            'the list could not be read completely',
          );
          final rows = list.rows.where((row) => row.vaultId == id).toList();
          check(
            rows.length == 2 && rows.every((row) => row.lostAt != null),
            'the list does not name both Hosts',
          );
          final changed = rows.where((row) => row.changed).length;
          return (open: rows.length - changed, changed: changed);
        }

        check(
          await toReplace() == (open: 2, changed: 0),
          'unchanged passwords are not open',
        );
        await openVault(a.app, id);
        final current = a.app.hosts.singleWhere((h) => h.id == host.id);
        await whenListed(
          a.app,
          () => a.app.saveHost(
            HostRecord.fromJson({...current.toJson(), 'name': '$name-renamed'}),
          ),
        );
        await openVault(a.app, id);
        check(
          await toReplace() == (open: 2, changed: 0),
          'renaming a Host counts as a new password',
        );
        await whenListed(
          a.app,
          () => a.app.saveHost(
            syntheticHost(
              '$name-renamed',
              20,
              id: host.id,
              password: 'another-synthetic-value',
            ),
          ),
        );
        await openVault(a.app, id);
        check(
          await toReplace() == (open: 1, changed: 1),
          'a replaced password is not recognized',
        );
        for (final MapEntry(key: device, value: home) in personal.entries) {
          if (device == o) continue;
          await device.app.selectVault(home);
          await idle(device.app);
        }
      } catch (error, stack) {
        throw AcceptanceFailure(
          '$stage: ${safeError(error)} ${codeAt(stack)}'.trimRight(),
        );
      }
    });
  }, timeout: const Timeout(Duration(minutes: 10)));
}
