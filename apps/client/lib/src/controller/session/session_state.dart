import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart' as cryptography;
import 'package:flutter/foundation.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../auth/account_mfa_settings.dart';
import '../../../auth/local_password_verifier.dart';
import '../../../auth/session_credentials.dart';
import '../../../controller/workspace_types.dart';
import '../../../crypto/vault_crypto.dart';
import '../../../domain/instance_access.dart';
import '../../../l10n/l10n.dart';
import '../../../storage/database_quarantine.dart';
import '../../../storage/offline_vault_catalog.dart';

/// Login identity, account policy and the lifetime shared by workspace operations.
mixin SessionState on AdminSession {
  VaultCrypto get crypto;
  @protected
  SessionUpdateNotifier get sessionUpdateNotifier;
  @protected
  SessionScope? currentSessionScope();

  @protected
  late final localPassword = LocalPasswordVerifier(crypto);

  /// A successful local unwrap is valid only for the requesting workspace.
  Future<bool> verifyAccountPasswordLocally(String password) async {
    final profile = account;
    final client = api;
    if (profile == null) return false;
    final owner = workspaceOwner;
    final scope = authScopeToken;
    return localPassword.verify(
      profile: profile,
      password: password,
      isCurrent: () =>
          !workspaceDisposed &&
          workspaceOwner == owner &&
          authScopeToken == scope &&
          account?.accountId == profile.accountId &&
          account?.deviceId == profile.deviceId &&
          account?.accountKeyEnvelopeVersion ==
              profile.accountKeyEnvelopeVersion,
      prelogin: signedInUsername == null || client == null
          ? null
          : () => preloginCurrentAccount(client),
    );
  }

  ClientStage stage = ClientStage.server;

  WorkspacePage page = WorkspacePage.hosts;

  @override
  ApiClient? api;

  InstanceInfo? _serverInstance;
  InstanceInfo? _effectiveInstance;
  int? _appliedTier;

  InstanceInfo? get instance {
    final raw = _serverInstance;
    final tier = _account?.policy['business_tier'];
    if (raw == null || tier is! int) return raw;
    if (_appliedTier != tier || _effectiveInstance == null) {
      _appliedTier = tier;
      _effectiveInstance = raw.forSubscription(tier);
    }
    return _effectiveInstance;
  }

  set instance(InstanceInfo? value) {
    _serverInstance = value;
    _effectiveInstance = null;
  }

  AuthSession? _session;

  AuthSession? get session => _session;

  set session(AuthSession? value) => setSession(value);

  // An adopted token rotation keeps the login alive. A new sign-in on the
  // same device supersedes pending work even if the account IDs match.
  Object _loginLifetime = Object();

  @protected
  Object get workspaceOwner => (api, _loginLifetime);

  @protected
  void setSession(AuthSession? value, {bool rotating = false}) {
    if (!identical(value, _session) &&
        (!rotating ||
            value == null ||
            value.accountId != _session?.accountId ||
            value.deviceId != _session?.deviceId)) {
      _loginLifetime = Object();
      _mfa.reset();
      localPassword.clear();
    }
    _session = value;
    final notifier = sessionUpdateNotifier;
    if (notifier is ScopedSessionUpdateNotifier) {
      (notifier as ScopedSessionUpdateNotifier).watchScope(
        currentSessionScope(),
      );
    }
  }

  AccountProfile? _account;

  AccountProfile? get account => _account;

  /// Replacing the profile is the only way the instance-admin flag changes in
  /// a signed-in session. When it is lost, the admin page selection and the
  /// lists loaded as an administrator go with it: otherwise the workspace
  /// would render Hosts with no sidebar entry highlighted, jump back to the
  /// panel if the flag returned, and show lists cached before the change.
  set account(AccountProfile? value) {
    final before = instanceAccess;
    final changedAccount =
        _account != null &&
        (_account?.accountId != value?.accountId ||
            _account?.deviceId != value?.deviceId);
    if (changedAccount ||
        (_account != null &&
            _account?.accountKeyEnvelopeVersion !=
                value?.accountKeyEnvelopeVersion)) {
      localPassword.clear();
    }
    if (changedAccount) _mfa.reset();
    _account = value;
    final after = instanceAccess;
    if (!changedAccount && !after.losesAnythingOf(before)) return;
    if (page == WorkspacePage.admin && !after.opensConsole) {
      page = WorkspacePage.hosts;
    }
    resetInstanceAdministration();
  }

  DeviceIdentity? identity;

  bool accountRecoveryBusy = false;

  late final _mfa = AccountMfaSettings(
    crypto: crypto,
    session: () {
      final client = api;
      final auth = session;
      if (workspaceDisposed ||
          workspaceLocked ||
          client == null ||
          auth == null ||
          auth.accountId != account?.accountId) {
        return null;
      }
      return (
        client: client,
        accountId: auth.accountId,
        login: (workspaceOwner, authScopeToken),
      );
    },
    prelogin: preloginCurrentAccount,
    canChange: () => !accountRecoveryBusy && !accountLifecycleBusy,
    changing: () {
      if (authenticatedUsername == null) {
        throw StateError(currentL10n.signInBeforeChangingMfaSettings);
      }
      errorMessage = null;
      noticeMessage = null;
    },
    notify: notifyListenersIfAlive,
  );

  bool? get accountMfaEnabled => _mfa.enabled;
  set accountMfaEnabled(bool? value) => _mfa.enabled = value;
  int? get accountMfaRecoveryCodesRemaining => _mfa.recoveryCodesRemaining;
  set accountMfaRecoveryCodesRemaining(int? value) =>
      _mfa.recoveryCodesRemaining = value;
  bool get accountMfaBusy => _mfa.busy;
  set accountMfaBusy(bool value) => _mfa.busy = value;
  Future<AccountMfaStatus> refreshAccountMfaStatus() => _mfa.refresh();
  Future<MfaTotpSetup> beginMfaTotpSetup({required String currentPassword}) =>
      _mfa.begin(currentPassword);
  Future<MfaRecoveryCodes> confirmMfaTotp({
    required String currentPassword,
    required String totpCode,
  }) => _mfa.confirm(currentPassword, totpCode);
  Future<MfaRecoveryCodes> rotateMfaRecoveryCodes({
    required String currentPassword,
    required String totpCode,
  }) => _mfa.rotate(currentPassword, totpCode);
  Future<void> disableMfaTotp({
    required String currentPassword,
    required String totpCode,
  }) => _mfa.disable(currentPassword, totpCode);

  bool get databaseRecoveryRequired =>
      databaseQuarantineRegistry.hasQuarantinedDatabase;

  @protected
  int loginGeneration = 0;

  @protected
  int serverSelectionGeneration = 0;

  @internal
  bool get workspaceDisposed;

  String? serverUrl;

  @protected
  String? signedInUsername;

  /// The signed-in account's username. [signedInUsername] is what was
  /// typed at sign-in, possibly the email, and stays the name this device
  /// files its session under.
  String? get authenticatedUsername =>
      signedInUsername == null ? null : account?.username ?? signedInUsername;

  @protected
  bool isCurrentAccountName(String name) =>
      name == signedInUsername ||
      name == account?.username ||
      name == account?.email;

  /// Whether the server gives accounts an email beside the username.
  bool get accountEmailAvailable =>
      instance?.capabilities.contains('account_email_v1') ?? false;

  /// What [ApiClient.prelogin] answers for the signed-in account. An
  /// administrator may have renamed it since this device last asked, and the
  /// server answers a name it doesn't know with made-up parameters; the
  /// account id tells them apart.
  Future<Map<String, dynamic>> preloginCurrentAccount(ApiClient client) async {
    final name = authenticatedUsername;
    if (name == null) throw StateError(currentL10n.signInFirst);
    final accountId = session?.accountId ?? account?.accountId;
    final owner = workspaceOwner;
    final prelogin = await client.prelogin(name);
    if (workspaceDisposed || owner != workspaceOwner) {
      throw StateError(currentL10n.theAccountSessionChangedSignIn);
    }
    final answered = prelogin['account_id'];
    if (answered == null || answered == accountId) return prelogin;
    final profile = await client.accountProfile();
    if (workspaceDisposed || owner != workspaceOwner) {
      throw StateError(currentL10n.theAccountSessionChangedSignIn);
    }
    final current = profile.username;
    if (profile.accountId != accountId || current == null || current == name) {
      return prelogin;
    }
    if (account?.accountId == accountId) account = profile;
    return client.prelogin(current);
  }

  /// Root administrator. Admins and auditors are [instanceAccess].
  @override
  bool get isInstanceAdmin => account?.policy['instance_admin'] == true;

  InstanceAccess get instanceAccess =>
      InstanceAccess.fromPolicy(account?.policy);

  @override
  bool canInstance(String capability) => instanceAccess.can(capability);

  bool get instanceRolesAvailable =>
      instance?.capabilities.contains('instance_roles_v1') ?? false;

  String? get currentAccountId =>
      account?.accountId ?? vaultPrincipal?.accountId;

  bool isCurrentAdminAccount(String userId) => currentAccountId == userId;

  @visibleForTesting
  set authenticatedUsernameForTesting(String? value) =>
      signedInUsername = value;

  String? errorMessage;

  String? noticeMessage;

  bool busy = false;

  bool accountLifecycleBusy = false;

  bool accountPasswordChangeBusy = false;

  String? accountDeletionPurgeAfter;

  bool _workspaceLocked = false;
  bool get workspaceLocked => _workspaceLocked;
  set workspaceLocked(bool value) {
    if (value && !_workspaceLocked) _mfa.reset();
    _workspaceLocked = value;
  }

  @protected
  int knownHostDecisionGeneration = 0;

  @internal
  void notifyListenersIfAlive() {
    if (!workspaceDisposed) notifyListeners();
  }

  // An authenticated account can temporarily have no accessible Vault (for
  // example after membership revocation or while an owner has not created a
  // replacement). Keep the account workspace available for device management
  // and Vault creation; Vault-scoped operations still require a repository.
  bool get authenticated => session != null && stage == ClientStage.workspace;

  @protected
  OfflineVaultCatalog? get cachedVaultSource => null;

  bool get usingCachedWorkspace => cachedVaultSource != null;

  // Local Vault and SSH checks need an owner, never a bearer session.
  @protected
  ({String accountId, String deviceId})? get vaultPrincipal {
    final live = session;
    if (live != null) {
      return (accountId: live.accountId, deviceId: live.deviceId);
    }
    final hint = cachedVaultSource?.hint;
    if (hint == null || workspaceDisposed || workspaceLocked) return null;
    return (accountId: hint.accountId, deviceId: hint.deviceId);
  }

  /// Equal values mean the same signed-in context: no sign-in, sign-out,
  /// account change or server activation happened in between.
  Object get authScopeToken => (loginGeneration, serverSelectionGeneration);

  Future<String> publicKeyFingerprint(String encodedKey) async {
    final digest = await cryptography.Sha256().hash(
      decodeBase64Url(encodedKey),
    );
    return 'SHA256:${base64Encode(digest.bytes).replaceAll('=', '')}';
  }

  @protected
  ApiClient requireApi() =>
      api ?? (throw StateError(currentL10n.configureTheServerAddressFirst));

  @protected
  int busyOwnerGeneration = 0;

  @protected
  void setBusy(bool value) {
    ++busyOwnerGeneration;
    busy = value;
    notifyListenersIfAlive();
  }

  @protected
  void showNotice(String value) {
    noticeMessage = value;
    notifyListeners();
  }

  @protected
  void showError(String value) {
    errorMessage = value;
    notifyListeners();
  }
}
