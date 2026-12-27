import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../credential_visibility/credential_visibility_api.dart';
import '../credential_visibility/credential_visibility_models.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_session.dart';

mixin AdminAccounts on AdminSession {
  bool get accountEmailAvailable;
  bool isCurrentAdminAccount(String userId);
  AccountProfile? get account;
  set account(AccountProfile? value);

  static const int adminAccountPageSize = 50;
  AdminAccountPage? adminAccountsPage;
  bool adminAccountsLoading = false;
  String? adminAccountsError;
  String? adminAccountActionBusyId;
  String? adminAccountActionError;
  String? adminAccountActionNotice;
  int _adminAccountsRequestGeneration = 0;
  static const int adminAccountInvitationsPageSize = 50;
  AdminAccountInvitationsPage? adminAccountInvitationsPage;
  bool adminAccountInvitationsLoading = false;
  bool adminAccountInvitationSubmitting = false;
  String? adminAccountInvitationsError;
  String? adminAccountInvitationActionError;

  /// The server's code for the refusal, for the form to place it by.
  String? adminAccountInvitationActionErrorCode;
  String? adminAccountInvitationNotice;
  String? adminAccountInvitationBusyId;
  String? adminAccountInvitationToken;
  String? adminAccountInvitationTokenUsername;
  String? adminAccountInvitationTokenEmail;
  DateTime? adminAccountInvitationTokenExpiresAt;
  int _adminAccountInvitationsRequestGeneration = 0;
  String? adminAccountSessionsUserId;
  AdminAccountSessionsPage? adminAccountSessionsPage;
  bool adminAccountSessionsLoading = false;
  String? adminAccountSessionsError;
  String? adminAccountSessionActionBusyId;
  int _adminAccountSessionsRequestGeneration = 0;
  int adminAccountSessionsPageOffset = 0;

  Future<void> loadAdminAccounts({int? offset}) async {
    if (!canInstance(InstanceCapability.accountsRead)) {
      resetInstanceAdministration();
      adminAccountsError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (offset != null && (offset < 0 || offset > 1000000)) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustBeBetween0And1000000,
      );
    }
    final client = api;
    if (client == null) {
      adminAccountsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestedOffset = offset ?? adminAccountsPage?.offset ?? 0;
    final requestGeneration = ++_adminAccountsRequestGeneration;
    adminAccountsLoading = true;
    adminAccountsError = null;
    adminAccountActionError = null;
    adminAccountActionNotice = null;
    notifyListeners();
    try {
      final page = await client.adminAccounts(
        limit: adminAccountPageSize,
        offset: requestedOffset,
      );
      if (requestGeneration != _adminAccountsRequestGeneration ||
          !canInstance(InstanceCapability.accountsRead)) {
        return;
      }
      if (page.limit != adminAccountPageSize ||
          page.offset != requestedOffset) {
        throw FormatException(
          currentL10n.invalidAdminAccountPaginationResponse,
        );
      }
      adminAccountsPage = page;
      final expandedUserId = adminAccountSessionsUserId;
      final expandedAccount = expandedUserId == null
          ? null
          : page.accounts
                .where((item) => item.userId == expandedUserId)
                .firstOrNull;
      if (expandedUserId != null &&
          (expandedAccount == null || expandedAccount.status == 'deleting')) {
        _resetAdminAccountSessions();
      }
    } catch (error) {
      if (requestGeneration != _adminAccountsRequestGeneration) return;
      adminAccountsError = friendlyError(error);
    } finally {
      if (requestGeneration == _adminAccountsRequestGeneration) {
        adminAccountsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> nextAdminAccountsPage() async {
    final page = adminAccountsPage;
    if (adminAccountsLoading || page == null || !page.hasNext) return;
    await loadAdminAccounts(offset: page.offset + page.limit);
  }

  Future<void> previousAdminAccountsPage() async {
    final page = adminAccountsPage;
    if (adminAccountsLoading || page == null || !page.hasPrevious) return;
    final previousOffset = page.offset - page.limit;
    await loadAdminAccounts(offset: previousOffset < 0 ? 0 : previousOffset);
  }

  Future<void> loadAdminAccountInvitations({int? offset}) async {
    if (!canInstance(InstanceCapability.accountsRead)) {
      _resetAdminAccountInvitations();
      adminAccountInvitationsError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (offset != null && (offset < 0 || offset > 1000000)) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustBeBetween0And1000000,
      );
    }
    final client = api;
    if (client == null) {
      adminAccountInvitationsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestedOffset = offset ?? adminAccountInvitationsPage?.offset ?? 0;
    final requestGeneration = ++_adminAccountInvitationsRequestGeneration;
    adminAccountInvitationsLoading = true;
    adminAccountInvitationsError = null;
    adminAccountInvitationActionError = null;
    adminAccountInvitationNotice = null;
    notifyListeners();
    try {
      final page = await client.adminAccountInvitations(
        limit: adminAccountInvitationsPageSize,
        offset: requestedOffset,
      );
      if (requestGeneration != _adminAccountInvitationsRequestGeneration ||
          !canInstance(InstanceCapability.accountsRead)) {
        return;
      }
      if (page.limit != adminAccountInvitationsPageSize ||
          page.offset != requestedOffset) {
        throw FormatException(
          currentL10n.invalidAdminAccountInvitationPaginationResponse,
        );
      }
      adminAccountInvitationsPage = page;
    } catch (error) {
      if (requestGeneration != _adminAccountInvitationsRequestGeneration) {
        return;
      }
      adminAccountInvitationsError = friendlyError(error);
    } finally {
      if (requestGeneration == _adminAccountInvitationsRequestGeneration) {
        adminAccountInvitationsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> nextAdminAccountInvitationsPage() async {
    final page = adminAccountInvitationsPage;
    if (adminAccountInvitationsLoading || page == null || !page.hasNext) {
      return;
    }
    await loadAdminAccountInvitations(offset: page.offset + page.limit);
  }

  Future<void> previousAdminAccountInvitationsPage() async {
    final page = adminAccountInvitationsPage;
    if (adminAccountInvitationsLoading || page == null || !page.hasPrevious) {
      return;
    }
    final previousOffset = page.offset - page.limit;
    await loadAdminAccountInvitations(
      offset: previousOffset < 0 ? 0 : previousOffset,
    );
  }

  /// [email] counts only where [accountEmailAvailable].
  Future<bool> issueAdminAccountInvitation({
    required String username,
    String? email,
    required int expiresInDays,
    // credential-visibility: optional per-invitation mode (null = default).
    CredentialVisibilityMode? credentialVisibility,
  }) async {
    adminAccountInvitationActionErrorCode = null;
    if (!canInstance(InstanceCapability.accountsWrite)) {
      adminAccountInvitationActionError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final normalizedUsername = username.trim().toLowerCase();
    if (normalizedUsername.isEmpty || expiresInDays < 1 || expiresInDays > 30) {
      adminAccountInvitationActionError = currentL10n.enterAValidAccountNameAnd;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminAccountInvitationActionError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminAccountInvitationSubmitting ||
        adminAccountInvitationBusyId != null) {
      return false;
    }
    adminAccountInvitationSubmitting = true;
    adminAccountInvitationActionError = null;
    adminAccountInvitationNotice = null;
    adminAccountInvitationToken = null;
    adminAccountInvitationTokenUsername = null;
    adminAccountInvitationTokenEmail = null;
    adminAccountInvitationTokenExpiresAt = null;
    final scope = adminScope;
    notifyListeners();
    final withEmail = accountEmailAvailable;
    try {
      final receipt = credentialVisibility == null
          ? await client.createAdminAccountInvitation(
              username: normalizedUsername,
              email: email,
              withEmail: withEmail,
              expiresInSeconds: Duration(days: expiresInDays).inSeconds,
            )
          : await CredentialVisibilityApi(client).createAccountInvitation(
              username: normalizedUsername,
              email: email,
              withEmail: withEmail,
              expiresInSeconds: Duration(days: expiresInDays).inSeconds,
              mode: credentialVisibility,
            );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite)) return false;
      adminAccountInvitationToken = receipt.token;
      adminAccountInvitationTokenUsername = receipt.username;
      adminAccountInvitationTokenEmail = receipt.email;
      adminAccountInvitationTokenExpiresAt = receipt.expiresAt;
      adminAccountInvitationNotice = currentL10n.invitationCreatedForUsername(
        receipt.username,
      );
      await Future.wait([
        loadAdminAccountInvitations(offset: 0),
        loadAdminAccounts(offset: adminAccountsPage?.offset ?? 0),
      ]);
      if (scope != adminScope) return false;
      return canInstance(InstanceCapability.accountsWrite) &&
          adminAccountInvitationToken != null;
    } catch (error) {
      if (scope != adminScope) return false;
      if (error is ApiException) {
        adminAccountInvitationActionErrorCode = error.code;
      }
      adminAccountInvitationActionError =
          error is ApiException && error.code == 'INSTANCE_ROLE_PROTECTED'
          ? currentL10n.adminRoleProtected
          : friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminAccountInvitationSubmitting = false;
        notifyListeners();
      }
    }
  }

  Future<bool> revokeAdminAccountInvitation({
    required String invitationId,
  }) async {
    if (!canInstance(InstanceCapability.accountsWrite)) {
      adminAccountInvitationActionError =
          currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    final invitation = adminAccountInvitationsPage?.invitations
        .where((item) => item.invitationId == invitationId)
        .firstOrNull;
    if (invitation == null || invitation.status != 'pending') {
      adminAccountInvitationActionError =
          currentL10n.thisInvitationIsNoLongerWaiting;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminAccountInvitationActionError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminAccountInvitationSubmitting ||
        adminAccountInvitationBusyId != null) {
      return false;
    }
    final refreshOffset = adminAccountInvitationsPage?.offset ?? 0;
    adminAccountInvitationBusyId = invitationId;
    adminAccountInvitationActionError = null;
    adminAccountInvitationNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final receipt = await client.revokeAdminAccountInvitation(
        invitationId: invitationId,
      );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          receipt.status != 'revoked') {
        return false;
      }
      await Future.wait([
        loadAdminAccountInvitations(offset: refreshOffset),
        loadAdminAccounts(offset: adminAccountsPage?.offset ?? 0),
      ]);
      if (scope != adminScope) return false;
      adminAccountInvitationNotice = currentL10n.invitationRevoked;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminAccountInvitationActionError = friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminAccountInvitationBusyId = null;
        notifyListeners();
      }
    }
  }

  void clearAdminAccountInvitationToken() {
    if (adminAccountInvitationToken == null &&
        adminAccountInvitationTokenUsername == null &&
        adminAccountInvitationTokenExpiresAt == null) {
      return;
    }
    adminAccountInvitationToken = null;
    adminAccountInvitationTokenUsername = null;
    adminAccountInvitationTokenEmail = null;
    adminAccountInvitationTokenExpiresAt = null;
    notifyListeners();
  }

  /// Changes the names an account signs in with. Errors go to the caller,
  /// which shows them beside the field they are about.
  Future<void> setAdminAccountNames({
    required String userId,
    required String username,
    required String? email,
    String? loginVerifier,
  }) async {
    final client = api;
    if (client == null) throw StateError(currentL10n.connectToTheServerFirst);
    final scope = adminScope;
    await client.setAdminAccountNames(
      userId: userId,
      username: username,
      email: email,
      loginVerifier: loginVerifier,
    );
    if (scope != adminScope || !identical(api, client)) return;
    if (isCurrentAdminAccount(userId)) {
      final profile = await client.accountProfile();
      if (scope != adminScope) return;
      if (account?.accountId == profile.accountId) account = profile;
      notifyListeners();
    }
    await loadAdminAccounts(offset: adminAccountsPage?.offset ?? 0);
    if (scope != adminScope) return;
    adminAccountActionError = null;
    adminAccountActionNotice = currentL10n.adminAccountNamesChanged;
    notifyListeners();
  }

  Future<bool> setAdminAccountStatus({
    required String userId,
    required String status,
    String? loginVerifier,
  }) async {
    final target = _findAdminAccount(userId);
    if (!_canManageAdminAccount(target)) return false;
    if (status != 'active' && status != 'disabled' ||
        target!.status == 'deleting' ||
        status == target.status) {
      adminAccountActionError = currentL10n.thisChangeCantBeMadeIn;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminAccountActionError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminAccountActionBusyId != null) return false;
    final refreshOffset = adminAccountsPage?.offset ?? 0;
    final refreshSessionsOffset = adminAccountSessionsUserId == userId
        ? adminAccountSessionsPage?.offset ?? 0
        : null;
    adminAccountActionBusyId = userId;
    adminAccountActionError = null;
    adminAccountActionNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final receipt = await client.setAdminAccountStatus(
        userId: userId,
        status: status,
        loginVerifier: loginVerifier,
      );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      if (refreshSessionsOffset != null) {
        await loadAdminAccountSessions(
          userId: userId,
          offset: refreshSessionsOffset,
        );
        if (scope != adminScope) return false;
      }
      await loadAdminAccounts(offset: refreshOffset);
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      adminAccountActionNotice = currentL10n
          .accountStatusUpdatedToStatusRevokedsessions(
            receipt.status,
            receipt.revokedSessions,
          );
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      // The caller asks for the password again.
      if (error is ApiException && error.code == 'REAUTH_REQUIRED') rethrow;
      if (error is ApiException &&
          error.code == 'ACCOUNT_DELETING' &&
          canInstance(InstanceCapability.accountsWrite) &&
          !isCurrentAdminAccount(userId)) {
        if (refreshSessionsOffset != null) {
          await loadAdminAccountSessions(
            userId: userId,
            offset: refreshSessionsOffset,
          );
          if (scope != adminScope) return false;
        }
        _markAdminAccountDeleting(userId);
        await loadAdminAccounts(offset: refreshOffset);
        if (scope != adminScope) return false;
      }
      adminAccountActionError =
          error is ApiException && error.code == 'INSTANCE_ROLE_PROTECTED'
          ? currentL10n.adminRoleProtected
          : friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminAccountActionBusyId = null;
        notifyListeners();
      }
    }
  }

  Future<bool> revokeAdminAccountSessions({
    required String userId,
    String? loginVerifier,
  }) async {
    final target = _findAdminAccount(userId);
    if (!_canManageAdminAccount(target)) return false;
    if (target!.status == 'deleting') {
      adminAccountActionError = currentL10n.anAccountBeingDeletedCantRevoke;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminAccountActionError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    if (adminAccountActionBusyId != null) return false;
    final refreshOffset = adminAccountsPage?.offset ?? 0;
    final refreshSessionsOffset = adminAccountSessionsUserId == userId
        ? adminAccountSessionsPage?.offset ?? 0
        : null;
    adminAccountActionBusyId = userId;
    adminAccountActionError = null;
    adminAccountActionNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final receipt = await client.revokeAdminAccountSessions(
        userId: userId,
        loginVerifier: loginVerifier,
      );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      if (refreshSessionsOffset != null) {
        await loadAdminAccountSessions(
          userId: userId,
          offset: refreshSessionsOffset,
        );
        if (scope != adminScope) return false;
      }
      await loadAdminAccounts(offset: refreshOffset);
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      adminAccountActionNotice = currentL10n.sessionsRevokedForSelectedAccount(
        receipt.revokedSessions,
      );
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      // The caller asks for the password again.
      if (error is ApiException && error.code == 'REAUTH_REQUIRED') rethrow;
      adminAccountActionError =
          error is ApiException && error.code == 'INSTANCE_ROLE_PROTECTED'
          ? currentL10n.adminRoleProtected
          : friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminAccountActionBusyId = null;
        notifyListeners();
      }
    }
  }

  Future<void> toggleAdminAccountSessions({required String userId}) async {
    if (adminAccountSessionsUserId == userId) {
      _resetAdminAccountSessions();
      notifyListeners();
      return;
    }
    final target = _findAdminAccount(userId);
    if (!_canManageAdminAccount(target, InstanceCapability.accountsRead)) {
      return;
    }
    _resetAdminAccountSessions();
    adminAccountSessionsUserId = userId;
    notifyListeners();
    await loadAdminAccountSessions(userId: userId, offset: 0);
  }

  Future<void> loadAdminAccountSessions({
    required String userId,
    int? offset,
  }) async {
    final target = _findAdminAccount(userId);
    if (!_canManageAdminAccount(target, InstanceCapability.accountsRead)) {
      return;
    }
    if (adminAccountSessionsUserId != userId) {
      adminAccountSessionsUserId = userId;
      adminAccountSessionsPage = null;
      adminAccountSessionsError = null;
      adminAccountSessionsPageOffset = 0;
    }
    if (offset != null && (offset < 0 || offset > 1000000)) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustBeBetween0And1000000,
      );
    }
    final client = api;
    if (client == null) {
      adminAccountSessionsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestedOffset = offset ?? adminAccountSessionsPageOffset;
    final requestGeneration = ++_adminAccountSessionsRequestGeneration;
    adminAccountSessionsLoading = true;
    adminAccountSessionsError = null;
    notifyListeners();
    try {
      final page = await client.adminAccountSessions(
        userId: userId,
        limit: adminAccountPageSize,
        offset: requestedOffset,
      );
      if (requestGeneration != _adminAccountSessionsRequestGeneration ||
          !canInstance(InstanceCapability.accountsRead) ||
          isCurrentAdminAccount(userId) ||
          adminAccountSessionsUserId != userId) {
        return;
      }
      if (page.limit != adminAccountPageSize ||
          page.offset != requestedOffset) {
        throw FormatException(
          currentL10n.invalidAdminAccountSessionsPaginationResponse,
        );
      }
      adminAccountSessionsPage = page;
      adminAccountSessionsPageOffset = page.offset;
    } catch (error) {
      if (requestGeneration != _adminAccountSessionsRequestGeneration) return;
      adminAccountSessionsError = friendlyError(error);
    } finally {
      if (requestGeneration == _adminAccountSessionsRequestGeneration) {
        adminAccountSessionsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> nextAdminAccountSessionsPage({required String userId}) async {
    final page = adminAccountSessionsPage;
    if (adminAccountSessionsLoading || page == null || !page.hasNext) return;
    await loadAdminAccountSessions(
      userId: userId,
      offset: page.offset + page.limit,
    );
  }

  Future<void> previousAdminAccountSessionsPage({
    required String userId,
  }) async {
    final page = adminAccountSessionsPage;
    if (adminAccountSessionsLoading || page == null || !page.hasPrevious) {
      return;
    }
    final previousOffset = page.offset - page.limit;
    await loadAdminAccountSessions(
      userId: userId,
      offset: previousOffset < 0 ? 0 : previousOffset,
    );
  }

  Future<bool> revokeAdminAccountSession({
    required String userId,
    required String sessionId,
  }) async {
    final target = _findAdminAccount(userId);
    if (!_canManageAdminAccount(target)) return false;
    if (adminAccountSessionsUserId != userId) {
      adminAccountActionError = currentL10n.openThisAccountsSessionListFirst;
      notifyListeners();
      return false;
    }
    final session = adminAccountSessionsPage?.sessions
        .where((item) => item.sessionId == sessionId)
        .firstOrNull;
    if (session == null || session.revokedAt != null) {
      adminAccountActionError = currentL10n.theSelectedSessionNoLongerExists;
      notifyListeners();
      return false;
    }
    if (adminAccountSessionActionBusyId != null ||
        adminAccountActionBusyId != null) {
      return false;
    }
    final client = api;
    if (client == null) {
      adminAccountActionError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final refreshAccountsOffset = adminAccountsPage?.offset ?? 0;
    final refreshSessionsOffset = adminAccountSessionsPage?.offset ?? 0;
    adminAccountSessionActionBusyId = sessionId;
    adminAccountActionError = null;
    adminAccountActionNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      final receipt = await client.revokeAdminAccountSession(
        userId: userId,
        sessionId: sessionId,
      );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      await loadAdminAccountSessions(
        userId: userId,
        offset: refreshSessionsOffset,
      );
      if (scope != adminScope) return false;
      await loadAdminAccounts(offset: refreshAccountsOffset);
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.accountsWrite) ||
          isCurrentAdminAccount(userId)) {
        return false;
      }
      adminAccountActionNotice = receipt.revoked
          ? currentL10n.selectedSessionRevoked
          : currentL10n.selectedSessionWasAlreadyRevoked;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminAccountActionError = friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminAccountSessionActionBusyId = null;
        notifyListeners();
      }
    }
  }

  AdminAccountMetadata? _findAdminAccount(String userId) => adminAccountsPage
      ?.accounts
      .where((item) => item.userId == userId)
      .firstOrNull;

  void _markAdminAccountDeleting(String userId) {
    final page = adminAccountsPage;
    if (page != null) {
      adminAccountsPage = AdminAccountPage(
        accounts: [
          for (final account in page.accounts)
            if (account.userId == userId)
              AdminAccountMetadata(
                userId: account.userId,
                username: account.username,
                status: 'deleting',
                createdAt: account.createdAt,
                activeDeviceCount: account.activeDeviceCount,
                activeSessionCount: account.activeSessionCount,
                email: account.email,
              )
            else
              account,
        ],
        total: page.total,
        limit: page.limit,
        offset: page.offset,
      );
    }
    if (adminAccountSessionsUserId == userId) {
      _resetAdminAccountSessions();
    }
    notifyListeners();
  }

  bool _canManageAdminAccount(
    AdminAccountMetadata? target, [
    String capability = InstanceCapability.accountsWrite,
  ]) {
    if (!canInstance(capability)) {
      adminAccountActionError = currentL10n.theCurrentAccountDoesntHaveInstance;
    } else if (target == null) {
      adminAccountActionError = currentL10n.theTargetAccountIsNoLonger;
    } else if (isCurrentAdminAccount(target.userId)) {
      adminAccountActionError = currentL10n.theCurrentlySignedInAdminAccount;
    } else if (target.status == 'deleting') {
      adminAccountActionError = currentL10n.anAccountBeingDeletedCantPerform;
    } else {
      return true;
    }
    notifyListeners();
    return false;
  }

  @override
  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    super.resetInstanceAdministration();
    _adminAccountsRequestGeneration++;
    adminAccountsPage = null;
    adminAccountsLoading = false;
    adminAccountsError = null;
    adminAccountActionBusyId = null;
    adminAccountActionError = null;
    adminAccountActionNotice = null;
    _resetAdminAccountInvitations();
    _resetAdminAccountSessions();
  }

  void _resetAdminAccountInvitations() {
    _adminAccountInvitationsRequestGeneration++;
    adminAccountInvitationsPage = null;
    adminAccountInvitationActionErrorCode = null;
    adminAccountInvitationsLoading = false;
    adminAccountInvitationSubmitting = false;
    adminAccountInvitationsError = null;
    adminAccountInvitationActionError = null;
    adminAccountInvitationNotice = null;
    adminAccountInvitationBusyId = null;
    adminAccountInvitationToken = null;
    adminAccountInvitationTokenUsername = null;
    adminAccountInvitationTokenEmail = null;
    adminAccountInvitationTokenExpiresAt = null;
  }

  void _resetAdminAccountSessions() {
    _adminAccountSessionsRequestGeneration++;
    adminAccountSessionsUserId = null;
    adminAccountSessionsPage = null;
    adminAccountSessionsLoading = false;
    adminAccountSessionsError = null;
    adminAccountSessionsPageOffset = 0;
    adminAccountSessionActionBusyId = null;
  }
}
