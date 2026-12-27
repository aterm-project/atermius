import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../auth/session_credentials.dart';

/// A stale caller may clear only the credentials it originally captured.
abstract interface class SessionRemoval {
  @protected
  Future<bool> clearLocalAuthenticatedState({
    bool signalRemoved = true,
    AuthSession? expectedSession,
    ApiClient? expectedApi,
    String? expectedBase,
    String? expectedUsername,
    bool expectedNoSession = false,
    bool removeMobilePushEndpoint = true,
    bool preserveStoredSession = false,
  });
}

/// A token-free event sent after the durable update has completed.
abstract interface class SessionSignals {
  @protected
  void signalSessionUpdate(
    String baseUrl,
    SessionCredentials credentials,
    SessionUpdateKind kind,
  );
}

/// Account-scoped recovery state presented by sign-in and security settings.
abstract interface class RecoveryStatus {
  String get accountRecoveryStatus;
  set accountRecoveryStatus(String value);
}

/// The only startup operations required by a background sync request.
abstract interface class RestoreSession {
  bool get waitingForSessionRestore;
  Future<void> restoreLastServer();
}
