// Small pieces for acceptance tests against an ALREADY DEPLOYED instance
// (copied from test/support/cloud_real_server.dart; nothing here starts a
// server). Nothing here may print or put into a failure message a username,
// password, token or the instance URL.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aterm_client/api/api_client.dart';
import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/cloud/cloud_access_service.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' show ClientException;
import 'package:sodium/sodium_sumo.dart';

/// A failed check. [message] is fixed text without account or instance data.
class AcceptanceFailure implements Exception {
  AcceptanceFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

void check(bool condition, String what) {
  if (!condition) throw AcceptanceFailure(what);
}

/// What may be said about an error: never its message, which can carry the
/// URL or an account name.
String safeError(Object error) => switch (error) {
  AcceptanceFailure() => error.message,
  ApiException() => 'HTTP ${error.statusCode} ${error.code}',
  CloudAccessException() => 'client refused: ${error.code}',
  _ => '${error.runtimeType}',
};

/// Runs [body] with output suppressed (app logs may name the instance) and
/// reports its failure by [safeError] only. Errors of the app's background
/// work are dropped; every step is checked by its own result.
Future<void> quietly(Future<void> Function() body) {
  final done = Completer<void>();
  runZonedGuarded(
    () async {
      try {
        await body();
        done.complete();
      } catch (error) {
        done.completeError(AcceptanceFailure(safeError(error)));
      }
    },
    (_, _) {},
    zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
  );
  return done.future;
}

/// Trusts one more certificate, for an instance that signs its own. Nothing
/// else about TLS verification changes.
void trustCertificate(String path) {
  final context = SecurityContext(withTrustedRoots: true)
    ..setTrustedCertificates(path);
  HttpOverrides.global = _TrustOne(context);
}

class _TrustOne extends HttpOverrides {
  _TrustOne(this.trusted);
  final SecurityContext trusted;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context ?? trusted);
}

typedef Credentials = ({String username, String password});

/// `{"owner":{"username":..,"password":..},"member":{..}}`, readable by the
/// current user only.
({Credentials owner, Credentials member}) readAccounts(String path) {
  final file = File(path);
  check(file.existsSync(), 'the accounts file does not exist');
  check(
    Platform.isWindows || file.statSync().mode & 0x3f == 0,
    'the accounts file must not be accessible to group or others (chmod 600)',
  );
  try {
    final json = jsonDecode(file.readAsStringSync()) as Map;
    Credentials account(String key) {
      final entry = json[key] as Map;
      return (
        username: (entry['username'] as String).trim().toLowerCase(),
        password: entry['password'] as String,
      );
    }

    final accounts = (owner: account('owner'), member: account('member'));
    check(
      accounts.owner.username != accounts.member.username,
      'the owner and member accounts must differ',
    );
    return accounts;
  } on AcceptanceFailure {
    rethrow;
  } catch (_) {
    // A parse error would quote the file, passwords included.
    throw AcceptanceFailure('the accounts file is not in the expected format');
  }
}

/// Per-device key prefix, so both test devices share the mock storage without
/// sharing secrets.
class PrefixedStorage extends FlutterSecureStorage {
  const PrefixedStorage(this.prefix);
  final String prefix;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => super.write(key: '$prefix$key', value: value);

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => super.read(key: '$prefix$key');

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => super.containsKey(key: '$prefix$key');

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => super.delete(key: '$prefix$key');
}

/// One new device of one account.
class Device {
  Device(SodiumSumo sodium, this.credentials, String storagePrefix)
    : app = AppController(
        sodium: sodium,
        database: ClientDatabase.forTesting(NativeDatabase.memory()),
        secureStore: ClientSecureStore(PrefixedStorage(storagePrefix)),
      ) {
    service = CloudAccessService(app);
  }

  final Credentials credentials;
  final AppController app;
  late final CloudAccessService service;

  String get accountId => app.account!.accountId;

  /// [secondStep] gives a one-time code for an account that needs one.
  Future<void> signIn(
    String url, {
    Future<String> Function()? secondStep,
  }) async {
    await app.configureServer(url);
    check(app.instance != null, 'the instance could not be reached');
    final mfa = await app.login(
      username: credentials.username,
      password: credentials.password,
    );
    if (mfa != null) {
      check(
        secondStep != null,
        'use test accounts without multi-factor sign-in',
      );
      await app.completeMfaLogin(
        username: credentials.username,
        password: credentials.password,
        challenge: mfa,
        code: await secondStep!(),
        useRecoveryCode: false,
      );
    }
    check(app.authenticated, 'sign-in did not open the workspace');
    await idle(app);
  }

  /// Revokes the devices of this dedicated test account, this run's own last
  /// (an earlier run may have lost the network before it could), then clears
  /// the local session.
  Future<void> revokeSelf() async {
    final api = app.api;
    final identity = app.identity;
    if (app.session == null || api == null || identity == null) return;
    final own = identity.deviceId;
    final devices = await retryLostConnection(api.devices);
    for (final device in devices) {
      final id = device['device_id'] as String;
      if (id == own || device['status'] != 'active') continue;
      await retryLostConnection(() => api.revokeDevice(id));
    }
    try {
      await retryLostConnection(() => api.revokeDevice(own));
    } on ApiException catch (error) {
      // The lost answer was a yes: the session went with the device.
      if (error.statusCode != 401) rethrow;
    }
    try {
      await app.logout();
    } catch (_) {
      // The session went with the device; logout still clears local state.
    }
  }
}

Future<void> idle(AppController app) async {
  for (var i = 0; i < 1200 && (app.syncing || app.busy); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// The public network may drop a connection before the answer. Only for reads
/// and for writes that may be repeated.
Future<T> retryLostConnection<T>(Future<T> Function() request) async {
  for (var attempt = 1; ; attempt++) {
    try {
      return await request();
    } catch (error) {
      final lost =
          error is SyncReadTransportUnavailableException ||
          error is ClientException ||
          error is SocketException;
      if (!lost || attempt == 4) rethrow;
      await Future<void>.delayed(Duration(seconds: attempt));
    }
  }
}

/// Selects [vaultId] and synchronizes it, failing unless that really happened:
/// an empty Host list must never come from a Vault that was not read.
Future<void> openVault(AppController app, String vaultId) async {
  await retryLostConnection(() => app.selectVault(vaultId));
  check(app.activeVault?.id == vaultId, 'a Vault could not be opened');
  await idle(app);
  await retryLostConnection(app.synchronize);
  await idle(app);
  check(
    !app.syncing && const {'idle', 'deletion_pending'}.contains(app.syncStatus),
    'a Vault could not be synchronized',
  );
}
