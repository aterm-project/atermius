import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../api/insecure_server.dart';
import '../../../api/server_transport.dart';
import '../../../auth/instance_trust.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/server_hosted.dart';
import '../../../storage/secure_store.dart';
import '../workspace_context.dart';
import '../workspace_support.dart';
import 'session_contracts.dart';

/// Validates an instance and hands off the previous workspace before activation.
mixin ServerSelection on WorkspaceContext implements SessionRemoval {
  ApiClient Function(String baseUrl)? get apiClientFactoryForTesting;
  ApiClient Function(String)? get insecureApiClientFactoryForTesting;
  InsecureServerPermission? get insecureServer;
  @protected
  void resetAuditState();
  Future<void> restorePendingFullAccountRecovery();
  Future<void> cancelPreparedAccountRecovery({
    bool force = false,
    bool clearStoredPending = true,
  });

  @protected
  late final instanceTrust = InstanceTrust(
    crypto: crypto,
    secureStore: secureStore,
    publicKeyFingerprint: publicKeyFingerprint,
  );

  PendingInstanceIdentityRecovery? get pendingInstanceIdentityRecovery =>
      instanceTrust.pendingInstanceIdentityRecovery;

  set pendingInstanceIdentityRecovery(PendingInstanceIdentityRecovery? value) =>
      instanceTrust.pendingInstanceIdentityRecovery = value;

  PendingInstanceReplacement? get pendingInstanceReplacement =>
      instanceTrust.pendingInstanceReplacement;

  set pendingInstanceReplacement(PendingInstanceReplacement? value) =>
      instanceTrust.pendingInstanceReplacement = value;

  bool _confirmingInstanceIdentityRecovery = false;

  /// Origin shown by the persistent "insecure connection" indicator.
  String? get insecureServerOrigin => insecureServer?.origin;

  Future<void> configureServer(String value, {bool showBusy = true}) =>
      _configureServer(value, showBusy: showBusy, allowInsecure: false);

  /// As [configureServer], with the user's explicit, confirmed,
  /// development-only opt-in for exactly this server address (see
  /// [ApiClient.insecureServer]). Never call it without that confirmation.
  Future<void> configureInsecureServer(String value, {bool showBusy = true}) =>
      _configureServer(value, showBusy: showBusy, allowInsecure: true);

  /// Connects the browser build to the server its page came from (see
  /// [serverHostedClient]). A page loaded over plain `http://` from another
  /// computer is connected with the insecure option, so its warning shows.
  Future<void> configureHostedServer({bool showBusy = true}) =>
      _configureServer(
        serverHostedOrigin,
        showBusy: showBusy,
        allowInsecure: serverHostedOverPlainHttp,
      );

  Future<void> _configureServer(
    String value, {
    required bool showBusy,
    required bool allowInsecure,
  }) async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress3);
    }
    final normalized = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (normalized.isEmpty) {
      throw FormatException(currentL10n.enterTheServerAddress);
    }
    instanceTrust.discard();
    setBusy(showBusy);
    ApiClient? candidate;
    try {
      syncHints.stop();
      candidate =
          (allowInsecure
              ? insecureApiClientFactoryForTesting?.call(normalized)
              : apiClientFactoryForTesting?.call(normalized)) ??
          ApiClient(baseUrl: normalized, allowInsecure: allowInsecure);
      final candidateInfo = await candidate.fetchInstance();
      if (workspaceDisposed) {
        candidate.close();
        return;
      }
      final ServerIdentityPin? previousPin;
      try {
        previousPin = await instanceTrust.verify(
          candidate.baseUrl,
          candidateInfo,
        );
      } on InstanceReplacedException catch (replaced) {
        final fingerprint = await publicKeyFingerprint(
          candidateInfo.signingPublicKey,
        );
        if (workspaceDisposed) {
          candidate.close();
          return;
        }
        instanceTrust.retainReplacement(
          candidate,
          replaced.pin,
          candidateInfo,
          fingerprint,
        );
        candidate = null;
        rethrow;
      }
      if (workspaceDisposed) {
        candidate.close();
        return;
      }
      if (previousPin != null) {
        await instanceTrust.retainRecovery(
          baseUrl: candidate.baseUrl,
          api: candidate,
          info: candidateInfo,
          pin: previousPin,
        );
        candidate = null;
        errorMessage = instanceIdentityRecoveryMessage;
        notifyListeners();
        throw const InstanceIdentityRecoveryRequiredException();
      }
      final activatingCandidate = candidate;
      candidate = null;
      await activateConfiguredServer(activatingCandidate, candidateInfo);
    } catch (error) {
      // Before activation starts, this method still owns the temporary client.
      // After that point activateConfiguredServer owns its lifecycle.
      if (candidate != null && !identical(api, candidate)) candidate.close();
      errorMessage = error is InstanceIdentityRecoveryRequiredException
          ? instanceIdentityRecoveryMessage
          : _serverConnectionError(error, allowInsecure: allowInsecure);
      rethrow;
    } finally {
      setBusy(false);
    }
  }

  /// With the insecure option off, a refused plain-HTTP address or an
  /// untrusted certificate points at the option instead of only reporting the
  /// failure. Nothing is relaxed here.
  String _serverConnectionError(Object error, {required bool allowInsecure}) {
    if (!allowInsecure) {
      if (error is ServerUrlRequiresHttpsException) {
        return '${friendlyError(error)} ${currentL10n.insecureServerHttpHint}';
      }
      if (isUntrustedCertificateError(error)) {
        return currentL10n.insecureServerCertificateHint;
      }
    }
    return friendlyError(error);
  }

  @protected
  Future<void> activateConfiguredServer(
    ApiClient candidate,
    InstanceInfo candidateInfo,
  ) async {
    final previousApi = api;
    final previousBase = previousApi?.baseUrl;
    final previousSession = session;
    final previousUsername = signedInUsername;
    final generation = ++serverSelectionGeneration;
    var clearStarted = false;
    var clearFinished = false;
    var candidatePublished = false;

    // An ApiClient instance owns its authenticated transport state and may be
    // captured by an in-flight Vault load or repository. Fence those users
    // before awaiting anything, including when the replacement has the same
    // base URL.
    vaultLoadsBlocked = true;
    ++vaultLoadGeneration;
    bool activationIsCurrent() =>
        !workspaceDisposed && generation == serverSelectionGeneration;

    try {
      await cancelPreparedAccountRecovery(
        force: true,
        clearStoredPending: false,
      );
      await drainVaultLoads();
      if (!activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      clearStarted = true;
      final cleared = await clearLocalAuthenticatedState(
        expectedSession: previousSession,
        expectedApi: previousApi,
        expectedBase: previousBase,
        expectedUsername: previousUsername,
        expectedNoSession: previousSession == null,
        removeMobilePushEndpoint: false,
      );
      clearFinished = true;
      if (!cleared || !activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      // clearLocalAuthenticatedState releases its own load fence. Keep loads
      // fenced until the candidate is installed so there is no interval where
      // an old session can start a new request against the old API.
      vaultLoadsBlocked = true;
      await secureStore.saveLastServerSelection(
        SavedServerSelection(
          baseUrl: candidate.baseUrl,
          allowInsecure: candidate.insecureServer != null,
        ),
      );
      if (!activationIsCurrent() || !identical(api, previousApi)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }

      if (!identical(previousApi, candidate)) previousApi?.close();
      api = candidate;
      candidatePublished = true;
      instance = candidateInfo;
      resetAuditState();
      serverUrl = candidate.baseUrl;
      stage = candidateInfo.setupRequired
          ? ClientStage.register
          : ClientStage.login;
      errorMessage = null;
      noticeMessage = candidateInfo.setupRequired
          ? currentL10n.thisInstanceIsntInitializedYetCreate
          : null;
      vaultLoadsBlocked = false;
      if (!candidateInfo.setupRequired) {
        await restorePendingFullAccountRecovery();
      }
      if (!activationIsCurrent() || !identical(api, candidate)) {
        throw StateError(currentL10n.serverActivationWasSuperseded);
      }
      notifyListeners();
    } catch (_) {
      // If cleanup failed before it began, the old authenticated context is
      // still intact and may resume. Once cleanup began, fail closed instead
      // of permitting a partially retired repository or key map to be used.
      if (activationIsCurrent() &&
          !candidatePublished &&
          (!clearStarted || clearFinished)) {
        vaultLoadsBlocked = false;
      }
      if (candidatePublished && identical(api, candidate)) {
        if (activationIsCurrent()) {
          // The old authenticated scope was already completely cleared before
          // publication. If post-publication recovery restoration fails, drop
          // this candidate instead of leaving a closed client installed.
          vaultLoadsBlocked = true;
          ++serverSelectionGeneration;
          ++vaultLoadGeneration;
          await cancelPreparedAccountRecovery(
            force: true,
            clearStoredPending: false,
          );
          api = null;
          instance = null;
          serverUrl = null;
          stage = ClientStage.server;
          vaultLoadsBlocked = false;
          candidate.close();
        }
      } else if (!candidatePublished &&
          !identical(api, candidate) &&
          !identical(previousApi, candidate)) {
        // Activation owns an unpublished candidate even if a newer request
        // superseded this one while it waited for outstanding work.
        candidate.close();
      }
      rethrow;
    }
  }

  /// Accepts the new instance now answering at a saved address: forgets the
  /// sign-in state this device kept for the previous instance, pins the new
  /// identity and continues to sign-in or first-run setup.
  Future<void> confirmPendingInstanceReplacement() async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress);
    }
    final confirm = instanceTrust.replacementConfirmation();
    _confirmingInstanceIdentityRecovery = true;
    setBusy(true);
    try {
      final approved = await confirm();
      errorMessage = null;
      await activateConfiguredServer(approved.client, approved.info);
    } catch (error) {
      errorMessage = friendlyError(error);
      rethrow;
    } finally {
      _confirmingInstanceIdentityRecovery = false;
      if (workspaceDisposed) {
        busy = false;
      } else {
        setBusy(false);
      }
    }
  }

  Future<void> cancelPendingInstanceIdentityRecovery() async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress2);
    }
    final hadPending =
        pendingInstanceIdentityRecovery != null ||
        pendingInstanceReplacement != null;
    instanceTrust.discard();
    if (hadPending) errorMessage = null;
    notifyListeners();
  }

  Future<void> confirmPendingInstanceIdentityRecovery({
    required String candidateFingerprint,
  }) async {
    if (_confirmingInstanceIdentityRecovery) {
      throw StateError(currentL10n.serverIdentityConfirmationIsInProgress);
    }
    final confirm = instanceTrust.recoveryConfirmation(candidateFingerprint);
    _confirmingInstanceIdentityRecovery = true;
    setBusy(true);
    try {
      final approved = await confirm();
      await activateConfiguredServer(approved.client, approved.info);
    } finally {
      _confirmingInstanceIdentityRecovery = false;
      if (workspaceDisposed) {
        busy = false;
      } else {
        setBusy(false);
      }
    }
  }
}
