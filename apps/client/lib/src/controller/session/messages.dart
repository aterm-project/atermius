import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../auth/password_keyring.dart';
import '../../../l10n/l10n.dart';
import '../../../remote_access/contracts.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/ssh_service.dart';
import '../../../storage/client_database.dart';
import '../../../storage/database_quarantine.dart';

/// Maps domain and transport errors to the messages exposed to the UI.
mixin WorkspaceMessages on AdminSession {
  bool get accountEmailAvailable;
  @protected
  String? sourceDeviceName(String? deviceId);

  /// Whether [message] is in the language on screen: translated text has
  /// letters outside ASCII wherever the language is not English.
  static bool _readable(String message) =>
      currentL10n.localeName == 'en' ||
      message.codeUnits.any((unit) => unit > 0x7f);

  /// The code stays, short, for whoever helps with it.
  static String _apiErrorText(ApiException error) {
    final code = error.code;
    if (error.statusCode == 503) return currentL10n.errorServerBusy(code);
    if (error.statusCode >= 500) return currentL10n.errorServerFailed(code);
    if (_readable(error.message)) {
      return currentL10n.messageCode(error.message, code);
    }
    return switch (error.statusCode) {
      403 => currentL10n.errorForbidden(code),
      404 => currentL10n.errorNotFound(code),
      409 => currentL10n.errorConflict(code),
      413 => currentL10n.errorTooLarge(code),
      _ => currentL10n.errorRejected(code),
    };
  }

  @override
  String friendlyError(Object error) {
    if (error is RemoteAccessException) {
      return remoteSourceErrorText(
        error,
        deviceName: sourceDeviceName(error.deviceId),
      );
    }
    if (error is PasswordVaultKeyUnavailableException) {
      return currentL10n.passwordVaultKeyNotSyncedYet;
    }
    if (error is DatabaseRecoveryRequiredException) {
      return error.toString();
    }
    if (error is SnapshotBootstrapLimitException) {
      return currentL10n.errorSnapshotTooLarge;
    }
    if (error is SnapshotRedactionResurrectionException) {
      return currentL10n.theServerSnapshotContainsRecordsThis;
    }
    final sshMessage = sshConnectionFriendlyError(error);
    if (sshMessage != null) return sshMessage;
    if (error is ApiException) {
      switch (error.code) {
        case 'CLOUD_SSH_FAILED':
          return currentL10n.cloudSshConnectionFailed;
        case 'AUTH_REQUIRED':
          return currentL10n.theSignInStateExpiredSign;
        case 'DEVICE_REVOKED':
          return currentL10n.thisDeviceWasRevokedSignIn;
        case 'VAULT_CLIENT_CAPABILITY_REQUIRED':
        case 'DEVICE_CAPABILITY_REQUIRED':
          return currentL10n.someActiveDevicesInTheVault;
        case 'REAUTH_REQUIRED':
          return currentL10n.masterPasswordVerificationFailedTheDeletion;
        case 'VAULT_DELETION_WINDOW_EXPIRED':
          return currentL10n.theVaultDeletionGracePeriodHas;
        case 'VAULT_DELETION_PENDING':
          return currentL10n.thisVaultIsInItsDeletion;
        case 'ACCOUNT_OWNS_SHARED_VAULT':
          return currentL10n.theAccountIsStillTheOwner;
        case 'ACCOUNT_LAST_ORG_OWNER':
          return currentL10n.teamKeyLastOrgOwner;
        case 'ACCOUNT_DELETION_PENDING':
          return currentL10n.theAccountAlreadyHasAPending;
        case 'ACCOUNT_DELETION_WINDOW_EXPIRED':
          return currentL10n.theAccountDeletionGracePeriodHas;
        case 'ACCOUNT_DELETION_TRANSITION_CONFLICT':
          return currentL10n.theAccountStateJustChangedSign;
        // A server without account emails takes nothing else as a username.
        case 'INVALID_USERNAME':
          return accountEmailAvailable
              ? currentL10n.accountNameInvalid
              : currentL10n.accountEmailInvalid;
        case 'INVALID_EMAIL':
          return currentL10n.accountEmailInvalid;
        case 'INVALID_ACCOUNT_NAMES':
          return currentL10n.accountNameEmailMismatch;
        case 'USERNAME_TAKEN':
          return currentL10n.accountNameTaken;
        case 'EMAIL_TAKEN':
          return currentL10n.accountEmailTaken;
        case 'ROOT_USERNAME_FIXED':
          return currentL10n.accountRootNameFixed;
        case 'SETUP_CLOSED':
          return currentL10n.theInstanceIsAlreadyInitializedFirst;
        case 'REVISION_CONFLICT':
          return currentL10n.thisRecordWasUpdatedOnAnother;
        case 'RECORD_RESTORE_EXPIRED':
          final rawDeadline =
              error.details['restore_until'] ??
              error.details['restore_expires_at'];
          final deadline = rawDeadline is String
              ? DateTime.tryParse(rawDeadline)
              : null;
          final dateText = deadline == null
              ? ''
              : currentL10n.restoreDeadlineFormat(
                  DateFormat.yMMMd(currentL10n.localeName)
                      .add_jm()
                      .format(deadline.toLocal()),
                );
          return currentL10n.thisDeletedRecordIsPastThe(dateText);
        case 'RECORD_TOMBSTONED':
          return currentL10n.thisRecordIdIsReservedBy;
        case 'CURSOR_EXPIRED':
        case 'SNAPSHOT_EXPIRED':
        case 'SERVER_GENERATION_CHANGED':
          return currentL10n.theServerSyncCursorExpiredA;
        case 'RATE_LIMITED':
          return currentL10n.tooManyRequestsTryAgainLater;
        case 'BASIC_REQUIRED':
          return currentL10n.tierBasicRequired;
        case 'PRO_REQUIRED':
          return currentL10n.tierProRequired;
        case 'BUSINESS_REQUIRED':
          return currentL10n.tierBusinessRequired;
        case 'HEADLESS_NODE_LIMIT':
          return currentL10n.tierNodeLimit;
        case 'CLI_DEVICE_LOGIN_DISABLED':
          return currentL10n.instanceSecurityDeviceCodeDisabled;
        case 'NETWORK_BLOCKED':
          final seconds = error.retryAfterSeconds;
          return seconds == null
              ? currentL10n.instanceSecurityNetworkBlocked
              : currentL10n.instanceSecurityNetworkRetryAfter(seconds);
        case 'PG_ADMIN_ACTION_UNSUPPORTED':
          return currentL10n.theCurrentPostgresqlModeSupportsInstance;
      }
      return _apiErrorText(error);
    }
    if (error is ApiTransportException ||
        error is SyncReadTransportUnavailableException ||
        error is http.ClientException) {
      return currentL10n.couldntConnectToTheServer;
    }
    if (error is TimeoutException) {
      // Ours carry a translated sentence; `Future.timeout` sets a duration
      // and says "Future not completed".
      final message = error.duration == null ? error.message : null;
      return message ?? currentL10n.errorNoResponse;
    }
    if (error is FormatException) {
      // Parsers and protocol checks describe the fault in English, which
      // tells the person reading nothing.
      return error.source == null && _readable(error.message)
          ? error.message
          : currentL10n.errorUnreadableData;
    }
    // These carry a sentence written for the user; Dart's "Bad state: "
    // prefix is not part of it.
    if (error is StateError) return error.message;
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }

  String friendlyMfaSettingsError(Object error) {
    if (error is ApiException && error.code == 'REAUTH_REQUIRED') {
      return currentL10n.theCurrentMasterPasswordOrSix;
    }
    return friendlyError(error);
  }

  String friendlyMfaLoginError(Object error) {
    if (error is ApiException && error.code == 'AUTH_REQUIRED') {
      return currentL10n.mfaVerificationFailedTheCodeIs;
    }
    return friendlyError(error);
  }
}
