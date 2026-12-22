// Online acceptance of the instance administrator's organization routes with
// the REAL AppController against an ALREADY DEPLOYED instance. It starts
// nothing. Same environment variables and accounts file as
// team_flow_online_test.dart; the owner account must also be an instance
// administrator, the member account must not be one.
//
// An organization is left with an owner who is not the administrator, the
// administrator finds it, reads its details and takes it over. It holds no
// Vault, and is deleted and both devices are revoked also when a step fails.
import 'dart:io';
import 'dart:math';

import 'package:aterm_client/api/api_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'online_support.dart';

Future<Map<String, dynamic>?> listed(Device admin, String orgId) async {
  for (var offset = 0; ; offset += 100) {
    final page = await retryLostConnection(
      () => admin.service.api.adminOrganizations(limit: 100, offset: offset),
    );
    final rows = (page['organizations'] as List).cast<Map>();
    for (final row in rows) {
      if (row['org_id'] == orgId) return Map<String, dynamic>.from(row);
    }
    if (offset + rows.length >= (page['total'] as int) || rows.isEmpty) {
      return null;
    }
  }
}

Future<bool> belongsTo(Device device, String orgId) async {
  final answer = await retryLostConnection(device.service.api.orgs);
  return (answer['organizations'] as List).cast<Map>().any(
    (org) => org['org_id'] == orgId,
  );
}

Future<void> refused(Future<Object?> Function() request, String what) async {
  try {
    await request();
  } on ApiException catch (error) {
    check(const {403, 404}.contains(error.statusCode), what);
    return;
  }
  throw AcceptanceFailure(what);
}

void main() {
  final url = Platform.environment['ATERMIUS_ONLINE_URL'] ?? '';
  final accountsFile =
      Platform.environment['ATERMIUS_ONLINE_ACCOUNTS_FILE'] ?? '';
  if (url.isEmpty || accountsFile.isEmpty) {
    test(
      'organization administration on a deployed instance',
      () {},
      skip:
          'set ATERMIUS_ONLINE_URL and ATERMIUS_ONLINE_ACCOUNTS_FILE to run '
          'against a deployed instance',
    );
    return;
  }

  test('organization administration on a deployed instance', () async {
    final savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = savedDebugPrint);

    final random = Random.secure();
    final name =
        'acceptance-${List.generate(10, (_) => random.nextInt(16).toRadixString(16)).join()}';
    String? orgId;
    Device? admin;
    Device? member;
    addTearDown(
      () => quietly(() async {
        final failures = <String>[];
        if (orgId case final id?) {
          // Whoever owns it now may delete it.
          Object? last;
          for (final device in [admin, member]) {
            if (device == null || !device.app.authenticated) continue;
            try {
              await device.service.api.deleteOrg(id);
              last = null;
              break;
            } catch (error) {
              last = error;
            }
          }
          if (last != null) {
            failures.add('delete the organization (${safeError(last)})');
          }
        }
        for (final device in [member, admin]) {
          if (device == null) continue;
          try {
            await device.revokeSelf();
          } catch (error) {
            failures.add('revoke a test device (${safeError(error)})');
          }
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
        final a = admin = Device(sodium, accounts.owner, 'owner.');
        await a.signIn(url);
        final m = member = Device(sodium, accounts.member, 'member.');
        await m.signIn(url);
        check(a.accountId != m.accountId, 'both sign-ins are one account');
        check(
          a.service.organizationsV2Available,
          'the instance has no organization administration',
        );

        stage = 'hand an organization to the member';
        final id = orgId =
            (await a.service.api.createOrg(name))['org_id'] as String;
        final invitation = await a.service.api.createInvitation(
          id,
          role: 'member',
          username: m.credentials.username,
          expiresInSeconds: 900,
        );
        await m.service.api.acceptInvitation(invitation['token'] as String);
        await a.service.api.setMemberRole(id, m.accountId, 'owner');
        await a.service.api.removeMember(id, a.accountId);
        check(!await belongsTo(a, id), 'the first owner is still a member');

        stage = 'refuse an account that is no administrator';
        await refused(
          () => m.service.api.adminOrganizations(),
          'a normal account may list all organizations',
        );
        await refused(
          () => m.service.api.adminOrganization(id),
          'a normal account may read the administrator view',
        );
        await refused(
          () => m.service.api.adminSetOrganizationOwner(id, m.accountId),
          'a normal account may appoint an owner',
        );

        stage = 'find the organization as administrator';
        final row = await listed(a, id);
        check(row != null, 'the administrator does not see the organization');
        check(
          row!['name'] == name &&
              row['member_count'] == 1 &&
              row['active_owner_count'] == 1 &&
              '${row['owner_usernames']}' == '[${m.credentials.username}]',
          'the administrator list shows other figures',
        );
        final detail = await a.service.api.adminOrganization(id);
        check(
          (detail['members'] as List).length == 1 &&
              (detail['members'] as List).cast<Map>().single['user_id'] ==
                  m.accountId,
          'the details show other members',
        );

        stage = 'take the organization over';
        await a.service.api.adminSetOrganizationOwner(id, a.accountId);
        check(await belongsTo(a, id), 'the administrator did not become owner');
        final after = await listed(a, id);
        check(
          after?['active_owner_count'] == 2 && after?['member_count'] == 2,
          'the take-over replaced the earlier owner',
        );
        final log = await a.service.api.orgAudit(id);
        check(
          (log['events'] as List).cast<Map>().any(
            (e) => '${e['action'] ?? e['event']}' == 'org.owner_set_by_admin',
          ),
          'the take-over is missing in the activity log',
        );
      } catch (error, stack) {
        throw AcceptanceFailure(
          '$stage: ${safeError(error)} ${codeAt(stack)}'.trimRight(),
        );
      }
    });
  }, timeout: const Timeout(Duration(minutes: 5)));
}
