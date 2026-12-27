import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/account_recovery_settings.dart';
import '../vault/workspace_keys.dart';
import '../workspace_context.dart';

/// Serializes recovery context uploads and owns the active recovery settings.
mixin RecoverySettings on WorkspaceContext {
  @protected
  Future<void> uploadAccountVaultKeys(
    ApiClient client,
    AuthSession auth,
    Uint8List accountKey,
  );

  @protected
  late final recoverySettings = AccountRecoverySettings(
    crypto: crypto,
    recoveryCrypto: recoveryCrypto,
    keysForVault: (vaultId) => WorkspaceKeys.of(this).vaults.byVersion[vaultId],
  );

  String get accountRecoveryStatus => recoverySettings.status;

  set accountRecoveryStatus(String value) => recoverySettings.status = value;

  List<AccountRecoveryContext> get accountRecoveryRequiredContexts =>
      recoverySettings.requiredContexts;

  set accountRecoveryRequiredContexts(List<AccountRecoveryContext> value) =>
      recoverySettings.requiredContexts = value;

  List<AccountRecoveryContext> get accountRecoveryPresentContexts =>
      recoverySettings.presentContexts;

  set accountRecoveryPresentContexts(List<AccountRecoveryContext> value) =>
      recoverySettings.presentContexts = value;

  @protected
  Future<void>? recoverySyncFuture;

  @protected
  bool recoverySyncRequested = false;

  @protected
  void clearRecoveryIdentity() => recoverySettings.clear();

  @protected
  @override
  Future<void> refreshRecoveryContextsAndUpload() {
    if (workspaceDisposed) {
      recoverySyncRequested = false;
      return Future<void>.value();
    }
    recoverySyncRequested = true;
    final running = recoverySyncFuture;
    if (running != null) return running;
    late final Future<void> future;
    future = _drainRecoveryContextRefreshes().whenComplete(() {
      if (identical(recoverySyncFuture, future)) recoverySyncFuture = null;
      if (recoverySyncRequested && !workspaceDisposed) {
        unawaited(refreshRecoveryContextsAndUpload());
      } else if (workspaceDisposed) {
        recoverySyncRequested = false;
      }
    });
    recoverySyncFuture = future;
    return future;
  }

  @protected
  @override
  Future<void> waitForRecoveryContextRefreshes() async {
    while (true) {
      final pending = recoverySyncFuture;
      if (pending == null) return;
      try {
        await pending;
      } catch (_) {
        // A failed best-effort refresh has still released its key references.
      }
    }
  }

  Future<void> _drainRecoveryContextRefreshes() async {
    while (recoverySyncRequested) {
      recoverySyncRequested = false;
      await _refreshRecoveryContextsAndUploadOnce();
    }
  }

  Future<void> _refreshRecoveryContextsAndUploadOnce() async {
    final auth = session;
    final currentApi = api;
    final currentAccount = account;
    final currentIdentity = identity;
    final currentAccountKey = WorkspaceKeys.of(this).account;
    if (auth == null ||
        currentApi == null ||
        currentAccount == null ||
        currentIdentity == null ||
        currentAccountKey == null ||
        auth.accountId != currentAccount.accountId ||
        auth.deviceId != currentIdentity.deviceId) {
      return;
    }
    try {
      await uploadAccountVaultKeys(currentApi, auth, currentAccountKey);
      await recoverySettings.refresh(
        currentApi: currentApi,
        auth: auth,
        currentIdentity: currentIdentity,
        currentAccountKey: currentAccountKey,
        instance: () => instance,
        sessionIsCurrent: () => identical(session, auth),
        apiIsCurrent: () => identical(api, currentApi),
        onChanged: notifyListeners,
      );
    } catch (_) {
      // Recovery metadata and keybox uploads are best-effort background work.
      // They must never turn a successful login, hydration, or Vault mutation
      // into an apparent failure. A later hydration retries missing boxes.
    }
  }
}
