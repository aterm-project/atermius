import '../api/api_client.dart';
import '../controller/workspace_types.dart' show OperationScopeEndedException;
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'account_verifier.dart';

/// The login identity stays stable across token refreshes. Signing back in on
/// the same device creates a different identity.
typedef MfaSession = ({ApiClient client, String accountId, Object login});

/// Keeps the last reported status. The caller owns a successful one-time
/// response. If that caller's session ended, discard its material here.
final class AccountMfaSettings {
  AccountMfaSettings({
    required this.session,
    required this.crypto,
    required this.prelogin,
    required this.canChange,
    required this.changing,
    required this.notify,
  });

  final MfaSession? Function() session;
  final VaultCrypto crypto;
  final Future<Map<String, dynamic>> Function(ApiClient) prelogin;
  final bool Function() canChange;
  final void Function() changing;
  final void Function() notify;

  bool? enabled;
  int? recoveryCodesRemaining;
  Object? _request;
  bool get busy => _request != null;
  set busy(bool value) {
    if (value) {
      _request ??= Object();
    } else {
      _request = null;
    }
  }

  void reset() {
    _request = null;
    enabled = null;
    recoveryCodesRemaining = null;
  }

  Future<AccountMfaStatus> refresh() =>
      _run((scope, _) => scope.client.accountMfaStatus());

  Future<MfaTotpSetup> begin(String password) =>
      _verify(password, (client, verifier) => client.setupMfaTotp(verifier));

  Future<MfaRecoveryCodes> confirm(String password, String code) => _verify(
    password,
    (client, verifier) =>
        client.confirmMfaTotp(currentLoginVerifier: verifier, totpCode: code),
  );

  Future<MfaRecoveryCodes> rotate(String password, String code) => _verify(
    password,
    (client, verifier) => client.rotateMfaRecoveryCodes(
      currentLoginVerifier: verifier,
      totpCode: code,
    ),
  );

  Future<void> disable(String password, String code) async {
    await _verify(
      password,
      (client, verifier) =>
          client.disableMfaTotp(currentLoginVerifier: verifier, totpCode: code),
    );
  }

  Future<T> _verify<T>(
    String password,
    Future<T> Function(ApiClient, String) action,
  ) => _run(
    (scope, check) => withAccountVerifier(
      client: scope.client,
      accountId: scope.accountId,
      crypto: crypto,
      password: password,
      prelogin: prelogin,
      action: (client, verifier) {
        // The account may have changed during password derivation.
        check();
        return action(client, verifier);
      },
    ),
    password: password,
  );

  Future<T> _run<T>(
    Future<T> Function(MfaSession, void Function()) execute, {
    String? password,
  }) async {
    final scope = session();
    final writing = password != null;
    if (scope == null) {
      throw StateError(
        writing
            ? currentL10n.signInBeforeChangingMfaSettings
            : currentL10n.signInBeforeViewingMfaSettings,
      );
    }
    if (writing) {
      if (password.length < 12) {
        throw FormatException(currentL10n.enterTheCurrentMasterPassword);
      }
      if (busy || !canChange()) {
        throw StateError(currentL10n.accountSecuritySettingsAreBeingProcessed);
      }
      changing();
    } else if (busy) {
      throw StateError(currentL10n.mfaSettingsAreBeingProcessed);
    }

    final request = _request = Object();
    bool current() => identical(_request, request) && scope == session();
    void check() {
      if (!current()) {
        throw const OperationScopeEndedException(serverCommitted: false);
      }
    }

    late final T result;
    try {
      notify();
      check();
      result = await execute(scope, check);
      if (!current()) {
        _discard(result);
        throw OperationScopeEndedException(serverCommitted: writing);
      }
      if (result is AccountMfaStatus) {
        enabled = result.enabled;
        recoveryCodesRemaining = result.recoveryCodesRemaining;
      } else if (result is MfaRecoveryCodes) {
        enabled = true;
        recoveryCodesRemaining = result.codes.length;
      }
    } finally {
      if (identical(_request, request)) {
        _request = null;
        notify();
      }
    }

    // A listener can synchronously sign out in the completion notification.
    if (scope != session()) {
      _discard(result);
      throw OperationScopeEndedException(serverCommitted: writing);
    }
    return result;
  }

  static void _discard(Object? result) {
    if (result is MfaTotpSetup) result.clear();
    if (result is MfaRecoveryCodes) result.clear();
  }
}
