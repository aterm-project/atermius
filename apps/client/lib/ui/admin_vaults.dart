import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_facts.dart';
import 'admin_panel.dart';
import 'admin_sync_policy_card.dart';
import 'admin_table.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'settings_scaffold.dart';

AdminPanelSection adminVaultsSection() => AdminPanelSection(
  id: 'instance-vaults',
  icon: Icons.folder_shared_outlined,
  title: (l10n) => l10n.adminPanelVaultsTitle,
  wide: true,
  available: (app) => app.canInstance(InstanceCapability.vaultsRead),
  onFirstShown: (app) {
    if (app.adminVaultsPage == null && !app.adminVaultsLoading) {
      unawaited(app.loadAdminVaults());
    }
    if (app.isInstanceAdmin &&
        app.instanceAdminSyncPolicy == null &&
        !app.instanceAdminSyncPolicyLoading) {
      unawaited(app.loadInstanceAdminSyncPolicy());
    }
  },
  builder: (_, app) => SettingsCards(
    children: [
      _AdminVaultsCard(app: app),
      if (app.isInstanceAdmin) InstanceAdminSyncPolicyCard(app: app),
    ],
  ),
);

class _AdminVaultsCard extends StatelessWidget {
  const _AdminVaultsCard({required this.app});

  final AppController app;

  Future<void> _open(BuildContext context, AdminVaultMetadata opened) =>
      showAdminDetails(
        context: context,
        app: app,
        title: context.l10n.adminVaultDetails,
        allowed: () =>
            app.page == WorkspacePage.admin &&
            app.canInstance(InstanceCapability.vaultsRead),
        builder: (context) => _AdminVaultDetails(
          app: app,
          vault:
              app.adminVaultsPage?.vaults
                  .where((vault) => vault.vaultId == opened.vaultId)
                  .firstOrNull ??
              opened,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final page = app.adminVaultsPage;
    final start = page == null || page.vaults.isEmpty ? 0 : page.offset + 1;
    final end = page == null ? 0 : page.offset + page.vaults.length;
    final busy = app.adminVaultsLoading || app.adminVaultQuotaSaving;
    return AdminCard(
      title: l10n.instanceVaultQuotas,
      actions: [
        AdminRefreshButton(
          tooltip: page == null ? l10n.loadVaults : l10n.refreshVaultList,
          busy: app.adminVaultsLoading,
          onPressed: app.adminVaultQuotaSaving
              ? null
              : () => unawaited(app.loadAdminVaults(offset: page?.offset ?? 0)),
        ),
      ],
      children: [
        if (app.adminVaultsLoading && page == null) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
          const SizedBox(height: 7),
          Text(l10n.readingVaultList),
        ],
        if (app.adminVaultsError case final error?) ...[
          const SizedBox(height: 12),
          Semantics(
            label: l10n.couldntLoadTheAdminVaultList,
            child: Text(
              l10n.couldntLoadTheVaultListError(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
        ],
        if (page case final value?) ...[
          const SizedBox(height: 8),
          Text(
            value.total == 0
                ? l10n.noVaultsFound
                : value.vaults.isEmpty
                ? l10n.noVaultsOnThisPage
                : l10n.showingStartEndOfAdmincountVaults(
                    start,
                    end,
                    adminCount(value.total),
                  ),
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
          if (value.vaults.isNotEmpty) ...[
            const SizedBox(height: 12),
            AdminTable(
              columns: [
                AdminColumn(l10n.adminColumnOwner, flex: 3),
                AdminColumn(l10n.adminUsersColumnStatus, width: 110),
                AdminColumn(l10n.stored, width: 100),
                AdminColumn(l10n.quota, width: 100),
                AdminColumn(l10n.adminUsersColumnCreated, width: 132),
              ],
              rows: [
                for (final vault in value.vaults)
                  AdminRow(
                    key: ValueKey('admin_vault_${vault.vaultId}'),
                    onTap: () => unawaited(_open(context, vault)),
                    cells: [
                      adminCellTitle(vault.ownerUsername),
                      AdminStatusPill(status: vault.state),
                      adminCell(context, adminBytes(vault.storedBytes)),
                      adminCell(context, adminBytes(vault.quotaBytes)),
                      adminCell(
                        context,
                        adminDate(context, vault.createdAt),
                        muted: true,
                      ),
                    ],
                    compact: [
                      adminCellTitle(vault.ownerUsername),
                      const SizedBox(height: 5),
                      AdminStatusPill(status: vault.state),
                      const SizedBox(height: 5),
                      adminCell(
                        context,
                        '${adminBytes(vault.storedBytes)} / '
                        '${adminBytes(vault.quotaBytes)}',
                        muted: true,
                      ),
                    ],
                  ),
              ],
            ),
          ],
          AdminPager(
            hasPrevious: value.hasPrevious,
            hasNext: value.hasNext,
            onPrevious: busy
                ? null
                : () => unawaited(app.previousAdminVaultsPage()),
            onNext: busy ? null : () => unawaited(app.nextAdminVaultsPage()),
          ),
        ],
      ],
    );
  }
}

class _AdminVaultDetails extends StatelessWidget {
  const _AdminVaultDetails({required this.app, required this.vault});

  final AppController app;
  final AdminVaultMetadata vault;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          vault.ownerUsername,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        AdminStatusPill(status: vault.state),
        const SizedBox(height: 8),
        AdminField(l10n.vaultId, vault.vaultId, id: true),
        AdminField(l10n.ownerUserId, vault.ownerUserId, id: true),
        AdminField(l10n.stored, adminBytes(vault.storedBytes)),
        AdminField(l10n.reservedUploads, adminBytes(vault.reservedUploadBytes)),
        AdminField(l10n.quota, adminBytes(vault.quotaBytes)),
        AdminField(
          l10n.createdAt,
          adminDate(context, vault.createdAt, time: true),
        ),
        if (app.adminVaultMutationError case final error?) ...[
          const SizedBox(height: 8),
          Semantics(
            label: l10n.couldntUpdateTheVaultQuota,
            child: Text(
              l10n.couldntUpdateTheVaultQuotaError(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
        ],
        if (app.adminVaultMutationNotice case final notice?) ...[
          const SizedBox(height: 8),
          Text(notice, style: TextStyle(color: context.palette.lime)),
        ],
        if (app.canInstance(InstanceCapability.vaultsQuota)) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: app.adminVaultQuotaSaving
                ? null
                : () => unawaited(_editAdminVaultQuota(context, app, vault)),
            icon: const Icon(Icons.storage_rounded),
            label: Text(l10n.editQuota),
          ),
        ],
      ],
    );
  }
}

Future<void> _editAdminVaultQuota(
  BuildContext context,
  AppController app,
  AdminVaultMetadata vault,
) async {
  final quotaBytes = await showAppDialog<int>(
    context: context,
    builder: (_) => _AdminVaultQuotaDialog(vault: vault),
  );
  if (quotaBytes == null || !context.mounted) return;
  await app.updateAdminVaultQuota(
    vaultId: vault.vaultId,
    quotaBytes: quotaBytes,
  );
}

class _AdminVaultQuotaDialog extends StatefulWidget {
  const _AdminVaultQuotaDialog({required this.vault});

  final AdminVaultMetadata vault;

  @override
  State<_AdminVaultQuotaDialog> createState() => _AdminVaultQuotaDialogState();
}

class _AdminVaultQuotaDialogState extends State<_AdminVaultQuotaDialog> {
  static const _mib = 1 << 20;
  static const _gib = 1 << 30;

  late int _unit = widget.vault.quotaBytes >= _gib ? _gib : _mib;
  late final int _initialUnit = _unit;
  late final String _initialText = _number(widget.vault.quotaBytes / _unit);
  late final TextEditingController _quotaController = TextEditingController(
    text: _initialText,
  );
  String? _error;

  static String _number(double value) =>
      value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

  @override
  void dispose() {
    _quotaController.dispose();
    super.dispose();
  }

  void _save() {
    final text = _quotaController.text.trim();
    // An untouched field keeps the exact bytes it was rounded from.
    if (text == _initialText && _unit == _initialUnit) {
      Navigator.of(context).pop(widget.vault.quotaBytes);
      return;
    }
    final amount = double.tryParse(text.replaceAll(',', '.'));
    final value = amount == null || !amount.isFinite
        ? null
        : (amount * _unit).round();
    if (value == null || value < _mib || value > maxAdminVaultQuotaBytes) {
      setState(() => _error = context.l10n.adminQuotaRange);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.editVaultQuota),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.vault.ownerUsername),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('admin_vault_quota_value'),
                controller: _quotaController,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: context.l10n.quota,
                  errorText: _error,
                  errorMaxLines: 2,
                ),
                onSubmitted: (_) => _save(),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 120,
              child: DropdownButtonFormField<int>(
                key: const ValueKey('admin_vault_quota_unit'),
                borderRadius: dropdownRadius(context),
                initialValue: _unit,
                items: const [
                  DropdownMenuItem(value: _mib, child: Text('MiB')),
                  DropdownMenuItem(value: _gib, child: Text('GiB')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _unit = value);
                },
              ),
            ),
          ],
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton(onPressed: _save, child: Text(context.l10n.saveQuota)),
    ],
  );
}
