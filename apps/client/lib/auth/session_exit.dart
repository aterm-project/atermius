import 'dart:async';

import '../api/api_client.dart';
import '../storage/secure_store.dart';
import 'session_credentials.dart';

/// A repeated lock or sign-out shares the active operation. A new login,
/// even on the same device, must never wait for or join an earlier one.
class SessionOperation<T> {
  Object? _owner;
  Future<T>? _running;

  Future<T>? active(Object owner) => owner == _owner ? _running : null;

  Future<T> run(Object owner, Future<T> Function() action) {
    final existing = active(owner);
    if (existing != null) return existing;
    final result = Completer<T>();
    _owner = owner;
    _running = result.future;
    result.complete(
      Future.sync(action).whenComplete(() {
        if (identical(_running, result.future)) {
          _owner = null;
          _running = null;
        }
      }),
    );
    return result.future;
  }
}

/// Either logout or window disposal can start the local removal. They share
/// the result even if the remote request fails after the window has closed.
class LogoutRevocation {
  LogoutRevocation(this._remove);
  final Future<bool> Function(bool serverConfirmed) _remove;
  Future<bool>? _pending;

  Future<bool> run({bool serverConfirmed = false}) =>
      _pending ??= _remove(serverConfirmed);
}

/// Coordinates durable revocation with refreshes and sign-ins in other tabs.
/// All reads and conditional removals use the same refresh lock as writers.
class SessionExit {
  SessionExit(this.store, this.lock);

  final ClientSecureStore store;
  final SessionRefreshLock lock;

  Future<bool> _replaced(
    String base,
    String? username,
    AuthSession auth,
  ) async {
    if (username == null) return false;
    final latest = await store.readSessionCredentials(
      base,
      username,
      auth.deviceId,
    );
    return latest != null &&
        (latest.accountId != auth.accountId ||
            latest.deviceId != auth.deviceId ||
            latest.refreshToken != auth.refreshToken);
  }

  LogoutRevocation prepareLogout({
    required String? base,
    required String? username,
    required AuthSession? auth,
    required bool Function() isCurrent,
  }) => LogoutRevocation((serverConfirmed) async {
    if (base == null || !isCurrent()) return false;
    await _clearResumeHint(
      base: base,
      username: username,
      auth: auth,
      isCurrent: isCurrent,
    );
    if (!isCurrent() || auth == null || username == null) return false;
    return removeCredentials(
      base: base,
      username: username,
      auth: auth,
      serverConfirmed: serverConfirmed,
    );
  });

  /// Deletion recovery starts without a session. Older clients locate their
  /// refresh token by username alone. Only remove the login that existed at
  /// the start of the request, under the same lock used by new sign-ins.
  Future<Future<bool> Function()> prepareAccountRemoval({
    required String base,
    required String username,
    required bool Function() isCurrent,
  }) async {
    final String? previous;
    try {
      previous = await lock.run(() => store.readRefreshToken(base, username));
    } catch (_) {
      return () async => false;
    }
    return () async {
      try {
        return await lock.run(() async {
          if (!isCurrent()) return false;
          final latest = await store.readRefreshToken(base, username);
          if (!isCurrent() || latest != previous) return true;
          await store.deleteRefreshToken(base, username);
          return true;
        });
      } catch (_) {
        return false;
      }
    };
  }

  Future<void> _clearResumeHint({
    required String base,
    required String? username,
    required AuthSession? auth,
    required bool Function() isCurrent,
  }) async {
    try {
      await lock.run(() async {
        if (!isCurrent()) return;
        if (auth != null && await _replaced(base, username, auth)) return;
        if (!isCurrent()) return;
        await store.clearSessionResumeHint(
          base,
          accountId: auth?.accountId,
          deviceId: auth?.deviceId,
        );
      });
    } catch (_) {
      // Conditional snapshot deletion is still authoritative.
    }
  }

  Future<bool> forgetRememberedKey({
    required String base,
    required String? username,
    required AuthSession auth,
    required bool Function() isCurrent,
  }) async {
    try {
      await lock.run(() async {
        if (!isCurrent()) return;
        try {
          if (await _replaced(base, username, auth)) return;
        } catch (_) {
          // The independent revocation veto must survive keychain read errors.
        }
        if (!isCurrent()) return;
        await store.clearRememberedAccountKey(
          base,
          accountId: auth.accountId,
          deviceId: auth.deviceId,
        );
      });
      return true;
    } catch (_) {
      // The caller must finish RAM retirement before reporting this failure.
      return false;
    }
  }

  /// A failed store operation can only be advertised as revocation to other
  /// tabs if the server has already confirmed the logout.
  Future<bool> removeCredentials({
    required String base,
    required String username,
    required AuthSession auth,
    required bool serverConfirmed,
  }) async {
    try {
      return await lock.run(
        () => store.deleteSessionCredentialsIfCurrent(
          base,
          username,
          deviceId: auth.deviceId,
          expectedRefreshToken: auth.refreshToken,
        ),
      );
    } catch (_) {
      return serverConfirmed;
    }
  }
}
