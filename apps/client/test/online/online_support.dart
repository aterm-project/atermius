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
import 'package:aterm_client/crypto/vault_crypto.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/storage/client_database.dart';
import 'package:aterm_client/storage/secure_store.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' show ClientException;
import 'package:sodium/sodium_sumo.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart'
    show WebSocketChannelException;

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
  WebSocketChannelException(:final Object inner) =>
    'WebSocket ${safeError(inner)}',
  WebSocketException() => 'WebSocketException ${error.httpStatusCode}',
  _ => '${error.runtimeType}',
};

/// Where in the client [stack] comes from: file and line only.
String codeAt(StackTrace stack) => RegExp(r'package:aterm_client/(\S+?:\d+)')
    .allMatches('$stack')
    .take(4)
    .map((match) => match[1])
    .join(' < ');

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
      super.createHttpClient(context ?? trusted)
        // A new connection for every request: the way to the test instance
        // drops connections that stay open.
        ..idleTimeout = Duration.zero;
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

/// Waits until [app] has nothing left to do. A request on a dropped connection
/// ends after 30 seconds only, and one pass makes several.
Future<void> idle(AppController app) async {
  final watch = Stopwatch()..start();
  bool working() => app.syncing || app.busy || app.syncStatus == 'syncing';
  while (working() && watch.elapsed < const Duration(seconds: 100)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// Runs [change] when the app is not just listing its Vaults again: until then
/// it answers "try changing it again shortly".
Future<T> whenListed<T>(AppController app, Future<T> Function() change) async {
  final watch = Stopwatch()..start();
  while (app.membershipRefreshActiveForTesting &&
      watch.elapsed < const Duration(seconds: 100)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  return change();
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
  for (var attempt = 1; attempt <= 6; attempt++) {
    await retryLostConnection(app.synchronize);
    await idle(app);
    // The pass itself may have lost its connection, and the next automatic
    // pass may already have started: only a finished pass counts.
    if (!app.syncing &&
        const {'idle', 'deletion_pending', 'read_only'}
            .contains(app.syncStatus)) {
      return;
    }
    await Future<void>.delayed(Duration(seconds: attempt));
  }
  throw AcceptanceFailure('a Vault could not be synchronized (${app.syncStatus})');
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

HostRecord syntheticHost(
  String name,
  int last, {
  String? id,
  String password = 'synthetic-not-a-secret',
}) => HostRecord(
  id: id ?? const Uuid().v4(),
  name: name,
  address: '192.0.2.$last',
  port: 22,
  protocol: HostProtocol.ssh,
  username: 'acceptance',
  login: HostLogin(kind: AuthKind.password, password: password),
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
  await whenListed(device.app, () => device.app.saveHost(host));
  await openVault(device.app, vaultId);
  check(device.app.pendingCount == 0, 'a Host was not synchronized');
  await device.app.selectVault(previous);
  await idle(device.app);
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
