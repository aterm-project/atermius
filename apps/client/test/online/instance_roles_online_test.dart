// Online acceptance of the instance roles with the REAL AppController against
// an ALREADY DEPLOYED instance. It starts nothing. Same environment variables
// and accounts file as team_flow_online_test.dart; the owner account must also
// be a root administrator (ATERMIUS_ADMIN_USERNAMES), the member account must
// not be one.
//
// The member gets each role in turn. A role needs two-step sign-in, so it is
// turned on for the member and off again. Until it is off, its secret is kept
// in a file next to the accounts file (current user only): a run that was cut
// short is cleaned up by the next one.
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/instance_access.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';

import 'online_support.dart';

const _step = 30;

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// RFC 6238, SHA-1, six digits.
String totp(String secret, int counter) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  final key = <int>[];
  var bits = 0;
  var value = 0;
  for (final letter in secret.split('')) {
    value = (value << 5) | alphabet.indexOf(letter);
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      key.add((value >> bits) & 0xff);
      value &= (1 << bits) - 1;
    }
  }
  final message = ByteData(8)..setUint64(0, counter);
  final mac = hash.Hmac(
    hash.sha1,
    key,
  ).convert(message.buffer.asUint8List()).bytes;
  final offset = mac.last & 0xf;
  final number =
      ByteData.sublistView(
        Uint8List.fromList(mac),
        offset,
        offset + 4,
      ).getUint32(0) &
      0x7fffffff;
  return (number % 1000000).toString().padLeft(6, '0');
}

/// One authenticator: the server takes each code once, so the next one waits
/// for the next step.
class Authenticator {
  Authenticator(this.secret);
  final String secret;
  int _used = 0;

  Future<String> next() async {
    while (_now() ~/ _step <= _used) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    _used = _now() ~/ _step;
    return totp(secret, _used);
  }
}

Future<String> loginVerifier(Device device) async {
  final client = device.app.api!;
  final prelogin = await retryLostConnection(
    () => client.prelogin(device.credentials.username),
  );
  final verifier = await device.app.crypto.deriveLoginVerifier(
    device.credentials.password,
    KdfParameters.fromJson(Map<String, dynamic>.from(prelogin['kdf'] as Map)),
  );
  return encodeBase64Url(verifier);
}

Future<void> refusedWith(
  Set<String> codes,
  Future<Object?> Function() request,
  String what,
) async {
  try {
    await request();
  } on ApiException catch (error) {
    check(codes.contains(error.code), '$what (${error.code})');
    return;
  }
  throw AcceptanceFailure(what);
}

Future<InstanceAccess> access(Device device) async {
  final me = await retryLostConnection(device.app.api!.accountProfile);
  return InstanceAccess.fromPolicy(me.policy);
}

void main() {
  final url = Platform.environment['ATERMIUS_ONLINE_URL'] ?? '';
  final accountsFile =
      Platform.environment['ATERMIUS_ONLINE_ACCOUNTS_FILE'] ?? '';
  test('one-time codes', () {
    // RFC 6238 appendix B, last six digits.
    const secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
    expect(totp(secret, 59 ~/ 30), '287082');
    expect(totp(secret, 1111111109 ~/ 30), '081804');
  });
  if (url.isEmpty || accountsFile.isEmpty) {
    test(
      'instance roles on a deployed instance',
      () {},
      skip:
          'set ATERMIUS_ONLINE_URL and ATERMIUS_ONLINE_ACCOUNTS_FILE to run '
          'against a deployed instance',
    );
    return;
  }

  test('instance roles on a deployed instance', () async {
    final savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = savedDebugPrint);

    final secretFile = File('$accountsFile.member-totp');
    Authenticator? authenticator;
    Device? root;
    Device? member;
    String? rootVerifier;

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

        final r = root;
        final m = member;
        final verifier = rootVerifier;
        if (r != null && m?.app.account != null && verifier != null) {
          await step('take the role away', () async {
            await retryLostConnection(
              () => r.service.api.adminRemoveRole(m!.accountId, verifier),
            );
          });
        }
        final codes = authenticator;
        if (m != null && codes != null && m.app.authenticated) {
          await step('turn two-step sign-in off', () async {
            await m.app.disableMfaTotp(
              currentPassword: m.credentials.password,
              totpCode: await codes.next(),
            );
            secretFile.deleteSync();
          });
        }
        for (final device in [m, r]) {
          if (device == null) continue;
          await step('revoke a test device', device.revokeSelf);
        }
        check(
          failures.isEmpty,
          'cleanup is incomplete: ${failures.join('; ')}',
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
        final r = root = Device(sodium, accounts.owner, 'owner.');
        await r.signIn(url);
        final m = member = Device(sodium, accounts.member, 'member.');
        if (secretFile.existsSync()) {
          authenticator = Authenticator(secretFile.readAsStringSync().trim());
        }
        await m.signIn(url, secondStep: authenticator?.next);
        final api = r.service.api;
        final theirs = m.service.api;
        check(r.app.instanceRolesAvailable, 'the instance has no roles');
        check((await access(r)).isRoot, 'the owner account is not root');
        final password = rootVerifier = await loginVerifier(r);
        final memberPassword = await loginVerifier(m);
        await api.adminRemoveRole(m.accountId, password);

        stage = 'refuse an account without a role';
        await refusedWith(
          const {'INSTANCE_ADMIN_REQUIRED'},
          theirs.adminRoles,
          'a normal account may list the roles',
        );

        stage = 'ask for the password again';
        await refusedWith(
          const {'REAUTH_REQUIRED'},
          () => api.adminSetRole(m.accountId, 'auditor', memberPassword),
          'a wrong password may appoint an auditor',
        );
        check((await access(m)).role == null, 'the refused role was stored');

        stage = 'keep a role closed without two-step sign-in';
        await api.adminSetRole(m.accountId, 'auditor', password);
        if (authenticator == null) {
          final blocked = await access(m);
          check(
            blocked.blockedByMfa && blocked.role == null,
            'the role is not reported as blocked',
          );
          await refusedWith(
            const {'INSTANCE_ADMIN_MFA_REQUIRED'},
            theirs.adminRoles,
            'a role works without two-step sign-in',
          );
          final setup = await m.app.beginMfaTotpSetup(
            currentPassword: m.credentials.password,
          );
          final secret = setup.secret!;
          secretFile.writeAsStringSync('');
          check(
            (await Process.run('chmod', ['600', secretFile.path])).exitCode ==
                0,
            'the secret file could not be protected',
          );
          secretFile.writeAsStringSync(secret, flush: true);
          final codes = Authenticator(secret);
          await m.app.confirmMfaTotp(
            currentPassword: m.credentials.password,
            totpCode: await codes.next(),
          );
          authenticator = codes;
        }

        stage = 'an auditor reads and changes nothing';
        final auditor = await access(m);
        check(
          auditor.role == 'auditor' &&
              auditor.can(InstanceCapability.accountsRead) &&
              !auditor.can(InstanceCapability.accountsWrite) &&
              !auditor.can(InstanceCapability.rolesWrite),
          'the auditor has other capabilities',
        );
        final roles = (await theirs.adminRoles())['roles'] as List;
        check(
          roles.cast<Map>().any(
                (e) =>
                    e['user_id'] == m.accountId &&
                    e['role'] == 'auditor' &&
                    e['mfa_enabled'] == true,
              ) &&
              roles.cast<Map>().any(
                (e) => e['user_id'] == r.accountId && e['role'] == 'root',
              ),
          'the list of roles is wrong',
        );
        await m.app.api!.adminAccounts(limit: 1, offset: 0);
        await m.app.api!.instanceAdminOverview();
        await refusedWith(
          const {'INSTANCE_ADMIN_REQUIRED'},
          () => theirs.adminSetRole(m.accountId, 'admin', memberPassword),
          'an auditor may give roles',
        );
        await refusedWith(
          const {'INSTANCE_ADMIN_REQUIRED'},
          () => m.app.api!.post(
            '/api/v1/admin/accounts/${r.accountId}/sessions/revoke',
            {'login_verifier': memberPassword},
          ),
          'an auditor may end sessions',
        );

        stage = 'an administrator is bounded';
        await api.adminSetRole(m.accountId, 'admin', password);
        check(
          (await access(m)).can(InstanceCapability.accountsWrite),
          'the administrator cannot change accounts',
        );
        final leaving = await theirs.adminOffboarding(r.accountId);
        check(
          (leaving['account'] as Map)['user_id'] == r.accountId &&
              leaving['direct_vaults'] is List &&
              leaving['owned_team_vaults'] is List,
          'the offboarding view is incomplete',
        );
        await refusedWith(
          const {'INSTANCE_ROLE_PROTECTED'},
          () => m.app.api!.put('/api/v1/admin/accounts/${r.accountId}/status', {
            'status': 'disabled',
            'login_verifier': memberPassword,
          }),
          'an administrator may disable a root administrator',
        );
        await refusedWith(
          const {'INSTANCE_ADMIN_REQUIRED'},
          () => theirs.adminSetRole(r.accountId, 'auditor', memberPassword),
          'an administrator may give roles',
        );

        stage = 'the role ends at once';
        await api.adminRemoveRole(m.accountId, password);
        await refusedWith(
          const {'INSTANCE_ADMIN_REQUIRED'},
          theirs.adminRoles,
          'a removed role still works',
        );
        check((await access(m)).role == null, 'the removed role is reported');
      } catch (error) {
        throw AcceptanceFailure('$stage: ${safeError(error)}');
      }
    });
  }, timeout: const Timeout(Duration(minutes: 6)));
}
