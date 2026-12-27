import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_session.dart';

mixin AdminVaultsAndAudit on AdminSession {
  bool get auditNewestFirstAvailable;

  static const int adminVaultPageSize = 50;
  AdminVaultPage? adminVaultsPage;
  bool adminVaultsLoading = false;
  String? adminVaultsError;
  bool adminVaultQuotaSaving = false;
  String? adminVaultMutationError;
  String? adminVaultMutationNotice;
  int _adminVaultsRequestGeneration = 0;
  InstanceAdminAuditPage? adminAuditPage;
  bool adminAuditLoading = false;
  String? adminAuditError;
  int adminAuditPageIndex = 0;
  final List<String?> _adminAuditPageCursors = [null];
  int _adminAuditRequestGeneration = 0;

  Future<void> loadAdminVaults({int? offset}) async {
    if (!canInstance(InstanceCapability.vaultsRead)) {
      resetInstanceAdministration();
      adminVaultsError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (offset != null && offset < 0) {
      throw ArgumentError.value(
        offset,
        'offset',
        currentL10n.mustNotBeNegative,
      );
    }
    final client = api;
    if (client == null) {
      adminVaultsError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestedOffset = offset ?? adminVaultsPage?.offset ?? 0;
    final requestGeneration = ++_adminVaultsRequestGeneration;
    adminVaultsLoading = true;
    adminVaultsError = null;
    adminVaultMutationError = null;
    adminVaultMutationNotice = null;
    notifyListeners();
    try {
      final page = await client.adminVaults(
        limit: adminVaultPageSize,
        offset: requestedOffset,
      );
      if (requestGeneration != _adminVaultsRequestGeneration ||
          !canInstance(InstanceCapability.vaultsRead)) {
        return;
      }
      if (page.limit != adminVaultPageSize || page.offset != requestedOffset) {
        throw FormatException(currentL10n.invalidAdminVaultPaginationResponse);
      }
      adminVaultsPage = page;
    } catch (error) {
      if (requestGeneration != _adminVaultsRequestGeneration) return;
      adminVaultsError = friendlyError(error);
    } finally {
      if (requestGeneration == _adminVaultsRequestGeneration) {
        adminVaultsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> nextAdminVaultsPage() async {
    final page = adminVaultsPage;
    if (adminVaultsLoading || page == null || !page.hasNext) return;
    await loadAdminVaults(offset: page.offset + page.limit);
  }

  Future<void> previousAdminVaultsPage() async {
    final page = adminVaultsPage;
    if (adminVaultsLoading || page == null || !page.hasPrevious) return;
    final previousOffset = page.offset - page.limit;
    await loadAdminVaults(offset: previousOffset < 0 ? 0 : previousOffset);
  }

  Future<bool> updateAdminVaultQuota({
    required String vaultId,
    required int quotaBytes,
  }) async {
    if (!canInstance(InstanceCapability.vaultsQuota)) {
      adminVaultMutationError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return false;
    }
    if (adminVaultQuotaSaving) return false;
    if (quotaBytes < 1 || quotaBytes > maxAdminVaultQuotaBytes) {
      adminVaultMutationError = currentL10n.theQuotaMustBeBetween1;
      notifyListeners();
      return false;
    }
    final client = api;
    if (client == null) {
      adminVaultMutationError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return false;
    }
    final refreshOffset = adminVaultsPage?.offset ?? 0;
    adminVaultQuotaSaving = true;
    adminVaultMutationError = null;
    adminVaultMutationNotice = null;
    final scope = adminScope;
    notifyListeners();
    try {
      await client.updateAdminVaultQuota(
        vaultId: vaultId,
        quotaBytes: quotaBytes,
      );
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.vaultsQuota)) return false;
      await loadAdminVaults(offset: refreshOffset);
      if (scope != adminScope) return false;
      if (!canInstance(InstanceCapability.vaultsQuota)) return false;
      adminVaultMutationNotice = currentL10n.adminQuotaUpdated;
      return true;
    } catch (error) {
      if (scope != adminScope) return false;
      adminVaultMutationError = friendlyError(error);
      return false;
    } finally {
      if (scope == adminScope) {
        adminVaultQuotaSaving = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadInstanceAdminAudit({bool reset = false}) async {
    if (reset) _resetInstanceAdminAuditState();
    if (!canInstance(InstanceCapability.auditRead)) {
      _resetInstanceAdminAuditState();
      adminAuditError = currentL10n.theCurrentAccountDoesntHaveInstance;
      notifyListeners();
      return;
    }
    if (adminAuditLoading) return;
    final client = api;
    if (client == null) {
      adminAuditError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_adminAuditRequestGeneration;
    final cursor = _adminAuditPageCursors[adminAuditPageIndex];
    adminAuditLoading = true;
    adminAuditError = null;
    notifyListeners();
    try {
      final page = await client.adminAudit(
        cursor: cursor,
        limit: 100,
        newestFirst: auditNewestFirstAvailable,
      );
      if (requestGeneration != _adminAuditRequestGeneration ||
          !canInstance(InstanceCapability.auditRead)) {
        return;
      }
      adminAuditPage = page;
    } catch (error) {
      if (requestGeneration != _adminAuditRequestGeneration) return;
      adminAuditError =
          error is ApiException && error.code == 'AUDIT_CURSOR_EXPIRED'
          ? currentL10n.theAdminAuditCursorExpiredThe
          : error is ApiException && error.code == 'INVALID_AUDIT_CURSOR'
          ? currentL10n.theAdminAuditCursorIsInvalid
          : friendlyError(error);
    } finally {
      if (requestGeneration == _adminAuditRequestGeneration) {
        adminAuditLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refreshInstanceAdminAudit() =>
      loadInstanceAdminAudit(reset: true);

  Future<void> nextInstanceAdminAuditPage() async {
    final page = adminAuditPage;
    if (adminAuditLoading || page == null || !page.hasMore) return;
    final cursor = page.nextCursor;
    if (cursor == null) return;
    _adminAuditPageCursors.removeRange(
      adminAuditPageIndex + 1,
      _adminAuditPageCursors.length,
    );
    _adminAuditPageCursors.add(cursor);
    adminAuditPageIndex++;
    await loadInstanceAdminAudit();
  }

  Future<void> previousInstanceAdminAuditPage() async {
    if (adminAuditLoading || adminAuditPageIndex < 1) return;
    adminAuditPageIndex--;
    await loadInstanceAdminAudit();
  }

  @override
  @protected
  @mustCallSuper
  void resetInstanceAdministration() {
    super.resetInstanceAdministration();
    _adminVaultsRequestGeneration++;
    adminVaultsPage = null;
    adminVaultsLoading = false;
    adminVaultsError = null;
    adminVaultQuotaSaving = false;
    adminVaultMutationError = null;
    adminVaultMutationNotice = null;
    _resetInstanceAdminAuditState();
  }

  void _resetInstanceAdminAuditState() {
    _adminAuditRequestGeneration++;
    adminAuditPage = null;
    adminAuditLoading = false;
    adminAuditError = null;
    adminAuditPageIndex = 0;
    _adminAuditPageCursors
      ..clear()
      ..add(null);
  }
}
