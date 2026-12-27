import '../api/api_client.dart';
import '../crypto/vault_crypto.dart';
import '../domain/canonical_uuid.dart';
import '../l10n/l10n.dart';
import '../storage/secure_store.dart';

class PendingInstanceIdentityRecovery {
  const PendingInstanceIdentityRecovery({
    required this.baseUrl,
    required this.pinnedIdentity,
    required this.candidate,
    required this.pinnedFingerprint,
    required this.candidateFingerprint,
    this.insecureServerOrigin,
  });

  final String baseUrl;
  final ServerIdentityPin pinnedIdentity;
  final InstanceInfo candidate;
  final String pinnedFingerprint;
  final String candidateFingerprint;

  /// Non-null when the server under review was contacted with the
  /// development-only insecure option; confirming keeps using it.
  final String? insecureServerOrigin;
}

/// The server address now answers as a different instance than the one this
/// device pinned: it was reinstalled or replaced, not merely re-keyed.
class PendingInstanceReplacement {
  const PendingInstanceReplacement({
    required this.baseUrl,
    required this.pinnedIdentity,
    required this.candidate,
    required this.candidateFingerprint,
    this.insecureServerOrigin,
  });

  final String baseUrl;
  final ServerIdentityPin pinnedIdentity;
  final InstanceInfo candidate;
  final String candidateFingerprint;
  final String? insecureServerOrigin;
}

class InstanceReplacedException extends FormatException {
  const InstanceReplacedException(super.message, this.pin);

  final ServerIdentityPin pin;
}

class InstanceIdentityRecoveryRequiredException implements Exception {
  const InstanceIdentityRecoveryRequiredException();

  @override
  String toString() => currentL10n.theServerSigningKeyDoesntMatch;
}

/// Owns unauthenticated clients awaiting a trust decision. Confirmation
/// transfers the approved client to the workspace, cancellation closes it.
class InstanceTrust {
  InstanceTrust({
    required this.crypto,
    required this.secureStore,
    required this.publicKeyFingerprint,
  });

  final VaultCrypto crypto;
  final ClientSecureStore secureStore;
  final Future<String> Function(String key) publicKeyFingerprint;

  ApiClient? _pendingInstanceIdentityRecoveryApi;
  PendingInstanceIdentityRecovery? pendingInstanceIdentityRecovery;
  ApiClient? _pendingInstanceReplacementApi;
  PendingInstanceReplacement? pendingInstanceReplacement;

  void retainReplacement(
    ApiClient candidate,
    ServerIdentityPin pin,
    InstanceInfo candidateInfo,
    String fingerprint,
  ) {
    _pendingInstanceReplacementApi = candidate;
    pendingInstanceReplacement = PendingInstanceReplacement(
      baseUrl: candidate.baseUrl,
      pinnedIdentity: pin,
      candidate: candidateInfo,
      candidateFingerprint: fingerprint,
      insecureServerOrigin: candidate.insecureServer?.origin,
    );
  }

  Future<ServerIdentityPin?> verify(String baseUrl, InstanceInfo info) async {
    final key = info.signingPublicKey;
    if (key.isEmpty ||
        !isCanonicalUuid(info.instanceId) ||
        !isCanonicalUuid(info.serverSpaceId) ||
        !crypto.verifyInstanceKeyTransitions(
          instanceId: info.instanceId,
          pinnedPublicKey: key,
          currentPublicKey: key,
          transitions: const [],
        )) {
      throw FormatException(currentL10n.theServerDidntProvideAValid);
    }
    final pin = await secureStore.readServerIdentityPin(baseUrl);
    if (pin == null) {
      // Trust on first use is scoped to this normalized server URL. Later key
      // changes require a complete transition chain signed by the pinned key.
      await secureStore.saveServerIdentityPin(
        baseUrl,
        ServerIdentityPin(
          instanceId: info.instanceId,
          serverSpaceId: info.serverSpaceId,
          signingPublicKey: key,
        ),
      );
      return null;
    }
    if (pin.instanceId != info.instanceId ||
        pin.serverSpaceId != info.serverSpaceId) {
      throw InstanceReplacedException(
        currentL10n.theServerInstanceIdentityChangedTo,
        pin,
      );
    }
    if (!crypto.verifyInstanceKeyTransitions(
      instanceId: info.instanceId,
      pinnedPublicKey: pin.signingPublicKey,
      currentPublicKey: key,
      transitions: info.signingKeyTransitions,
    )) {
      return pin;
    }
    if (pin.signingPublicKey != key) {
      await secureStore.saveServerIdentityPin(
        baseUrl,
        ServerIdentityPin(
          instanceId: info.instanceId,
          serverSpaceId: info.serverSpaceId,
          signingPublicKey: key,
        ),
      );
    }
    return null;
  }

  Future<void> retainRecovery({
    required String baseUrl,
    required ApiClient api,
    required InstanceInfo info,
    required ServerIdentityPin pin,
  }) async {
    final pinnedFingerprint = await publicKeyFingerprint(pin.signingPublicKey);
    final candidateFingerprint = await publicKeyFingerprint(
      info.signingPublicKey,
    );
    discard();
    _pendingInstanceIdentityRecoveryApi = api;
    pendingInstanceIdentityRecovery = PendingInstanceIdentityRecovery(
      baseUrl: baseUrl,
      pinnedIdentity: pin,
      candidate: info,
      pinnedFingerprint: pinnedFingerprint,
      candidateFingerprint: candidateFingerprint,
      insecureServerOrigin: api.insecureServer?.origin,
    );
  }

  void discard() {
    _pendingInstanceIdentityRecoveryApi?.close();
    _pendingInstanceIdentityRecoveryApi = null;
    pendingInstanceIdentityRecovery = null;
    _pendingInstanceReplacementApi?.close();
    _pendingInstanceReplacementApi = null;
    pendingInstanceReplacement = null;
  }

  /// Validate and capture the reviewed candidate before UI listeners run.
  Future<({ApiClient client, InstanceInfo info})> Function()
  replacementConfirmation() {
    final pending = pendingInstanceReplacement;
    final candidateApi = _pendingInstanceReplacementApi;
    if (pending == null || candidateApi == null) {
      throw StateError(currentL10n.theresNoServerIdentityRecoveryWaiting);
    }
    return () async {
      // Same guard as the key-rollback confirmation: act on what the server
      // says now, not on what was shown when the card appeared.
      final liveCandidate = await candidateApi.fetchInstance();
      if (pendingInstanceReplacement != pending ||
          _pendingInstanceReplacementApi != candidateApi) {
        throw StateError(currentL10n.theServerIdentityAwaitingConfirmationWas);
      }

      await _pinReviewedIdentity(
        pending.baseUrl,
        pending.pinnedIdentity,
        pending.candidate,
        liveCandidate,
        replacement: true,
      );
      pendingInstanceReplacement = null;
      _pendingInstanceReplacementApi = null;
      return (client: candidateApi, info: liveCandidate);
    };
  }

  Future<({ApiClient client, InstanceInfo info})> Function()
  recoveryConfirmation(String candidateFingerprint) {
    final pending = pendingInstanceIdentityRecovery;
    final candidateApi = _pendingInstanceIdentityRecoveryApi;
    if (pending == null || candidateApi == null) {
      throw StateError(currentL10n.theresNoServerIdentityRecoveryWaiting);
    }
    if (candidateFingerprint != pending.candidateFingerprint) {
      throw FormatException(currentL10n.theFingerprintYouEnteredDoesntMatch);
    }
    if (pending.pinnedIdentity.instanceId != pending.candidate.instanceId ||
        pending.pinnedIdentity.serverSpaceId !=
            pending.candidate.serverSpaceId) {
      throw FormatException(currentL10n.theServerInstanceIdChangedAnd);
    }
    return () async {
      // Refetch the public identity immediately before changing the pin. This
      // remains unauthenticated and prevents a stale review card from pinning a
      // different key that appeared while the user compared fingerprints.
      final liveCandidate = await candidateApi.fetchInstance();
      if (pendingInstanceIdentityRecovery != pending ||
          _pendingInstanceIdentityRecoveryApi != candidateApi) {
        throw StateError(currentL10n.theServerIdentityAwaitingConfirmationWas);
      }

      await _pinReviewedIdentity(
        pending.baseUrl,
        pending.pinnedIdentity,
        pending.candidate,
        liveCandidate,
        replacement: false,
      );
      pendingInstanceIdentityRecovery = null;
      _pendingInstanceIdentityRecoveryApi = null;
      return (client: candidateApi, info: liveCandidate);
    };
  }

  Future<void> _pinReviewedIdentity(
    String baseUrl,
    ServerIdentityPin pinnedIdentity,
    InstanceInfo candidate,
    InstanceInfo liveCandidate, {
    required bool replacement,
  }) async {
    if (liveCandidate.instanceId != candidate.instanceId ||
        liveCandidate.serverSpaceId != candidate.serverSpaceId ||
        liveCandidate.signingPublicKey != candidate.signingPublicKey ||
        !crypto.verifyInstanceKeyTransitions(
          instanceId: liveCandidate.instanceId,
          pinnedPublicKey: liveCandidate.signingPublicKey,
          currentPublicKey: liveCandidate.signingPublicKey,
          transitions: const [],
        )) {
      throw StateError(currentL10n.theServerIdentityChangedDuringConfirmation);
    }
    final storedPin = await secureStore.readServerIdentityPin(baseUrl);
    if (storedPin == null ||
        storedPin.instanceId != pinnedIdentity.instanceId ||
        storedPin.serverSpaceId != pinnedIdentity.serverSpaceId ||
        storedPin.signingPublicKey != pinnedIdentity.signingPublicKey) {
      throw StateError(currentL10n.thePinnedServerIdentityChangedDuring);
    }
    if (replacement) await secureStore.forgetServerSignInState(baseUrl);
    await secureStore.saveServerIdentityPin(
      baseUrl,
      ServerIdentityPin(
        instanceId: liveCandidate.instanceId,
        serverSpaceId: liveCandidate.serverSpaceId,
        signingPublicKey: liveCandidate.signingPublicKey,
      ),
    );
  }
}
