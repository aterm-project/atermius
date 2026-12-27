import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../api/api_client.dart';
import '../../../controller/workspace_types.dart';
import '../../../l10n/l10n.dart';
import '../workspace_context.dart';

/// Maintains account and Vault audit pages and their directory labels.
mixin ActivityLog on WorkspaceContext {
  List<AuditEvent> auditPageEvents = [];

  /// Who the audit page can name: usernames by account ID and device rows by
  /// device ID.
  final Map<String, String> auditUserNames = {};

  final Map<String, Map<String, dynamic>> auditDeviceRows = {};

  AuditScope auditScope = AuditScope.account;

  String? auditNextCursor;

  bool auditHasMore = false;

  bool auditLoading = false;

  String? auditError;

  int auditPageIndex = 0;

  final List<String?> _auditPageCursors = [null];

  int _auditRequestGeneration = 0;

  bool get auditHasPrevious => auditPageIndex > 0;

  bool get canReadActiveVaultAudit =>
      activeVault != null &&
      const {'owner', 'editor'}.contains(activeVault!.role);

  List<AuditEvent> get visibleAuditEvents => auditPageEvents
      .where(
        (event) => switch (auditScope) {
          AuditScope.account => event.scope == 'account',
          AuditScope.activeVault =>
            canReadActiveVaultAudit &&
                event.scope == 'vault' &&
                event.vaultId == activeVault?.id,
        },
      )
      .toList(growable: false);

  Future<void> selectAuditScope(AuditScope value) async {
    if (auditScope == value) return;
    auditScope = value;
    resetAuditState();
    await loadAudit();
  }

  /// Older servers only page the audit oldest first.
  bool get auditNewestFirstAvailable =>
      instance?.capabilities.contains('audit_newest_first') == true;

  Future<void> loadAudit({bool reset = false}) async {
    if (reset) resetAuditState();
    if (auditLoading) return;
    final client = api;
    if (client == null) {
      auditError = currentL10n.connectToTheServerFirst;
      notifyListeners();
      return;
    }
    final requestGeneration = ++_auditRequestGeneration;
    final cursor = _auditPageCursors[auditPageIndex];
    auditLoading = true;
    auditError = null;
    auditPageEvents = [];
    notifyListeners();
    try {
      final pageData = await client.audit(
        cursor: cursor,
        limit: 100,
        newestFirst: auditNewestFirstAvailable,
      );
      if (requestGeneration != _auditRequestGeneration) return;
      auditPageEvents = pageData.events;
      auditNextCursor = pageData.nextCursor;
      auditHasMore = pageData.hasMore;
      if (pageData.events.isNotEmpty) {
        unawaited(_loadAuditNames(client, requestGeneration));
      }
    } catch (error) {
      if (requestGeneration != _auditRequestGeneration) return;
      auditError = error is ApiException && error.code == 'AUDIT_CURSOR_EXPIRED'
          ? currentL10n.theAuditCursorExpiredTheServer
          : friendlyError(error);
      auditHasMore = false;
    } finally {
      if (requestGeneration == _auditRequestGeneration) {
        auditLoading = false;
        notifyListeners();
      }
    }
  }

  /// Best effort: what cannot be read is left unnamed.
  Future<void> _loadAuditNames(ApiClient client, int requestGeneration) async {
    final vaultId = auditScope == AuditScope.activeVault
        ? activeVault?.id
        : null;
    final users = <String, String>{
      if ((currentAccountId, authenticatedUsername) case (
        final id?,
        final name?,
      ))
        id: name,
    };
    final rows = <String, Map<String, dynamic>>{};
    Future<void> read(
      Future<List<Map<String, dynamic>>> Function() fetch,
      void Function(Map<String, dynamic> row) add,
    ) async {
      try {
        (await fetch()).forEach(add);
      } catch (_) {}
    }

    void addDevice(Map<String, dynamic> row) {
      if (row['device_id'] case final String id) rows[id] = row;
    }

    await read(client.devices, addDevice);
    if (vaultId != null) {
      await read(() => client.vaultDevices(vaultId), addDevice);
      await read(() => client.vaultMembers(vaultId), (row) {
        if ((row['user_id'], row['username']) case (
          final String id,
          final String name,
        )) {
          users[id] = name;
        }
      });
    }
    if (requestGeneration != _auditRequestGeneration) return;
    auditUserNames.addAll(users);
    auditDeviceRows.addAll(rows);
    notifyListenersIfAlive();
  }

  Future<void> refreshAudit() => loadAudit(reset: true);

  Future<void> nextAuditPage() async {
    if (auditLoading || !auditHasMore || auditNextCursor == null) return;
    _auditPageCursors.removeRange(auditPageIndex + 1, _auditPageCursors.length);
    _auditPageCursors.add(auditNextCursor);
    auditPageIndex++;
    await loadAudit();
  }

  Future<void> previousAuditPage() async {
    if (auditLoading || !auditHasPrevious) return;
    auditPageIndex--;
    await loadAudit();
  }

  @protected
  void resetAuditState() {
    _auditRequestGeneration++;
    auditPageEvents = [];
    auditUserNames.clear();
    auditDeviceRows.clear();
    auditNextCursor = null;
    auditHasMore = false;
    auditLoading = false;
    auditError = null;
    auditPageIndex = 0;
    _auditPageCursors
      ..clear()
      ..add(null);
  }
}
