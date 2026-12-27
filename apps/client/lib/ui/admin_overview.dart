import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_facts.dart';
import 'admin_panel.dart';
import 'admin_table.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'credential_visibility/database_encryption_status.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';

/// The section `/admin` itself stands for: the first of the registry.
const adminHomeSection = 'instance';

AdminPanelSection adminOverviewSection() => AdminPanelSection(
  id: adminHomeSection,
  icon: Icons.dns_outlined,
  title: (l10n) => l10n.instanceOverview,
  available: (app) => app.canInstance(InstanceCapability.overviewRead),
  onFirstShown: (app) {
    if (app.instanceAdminOverview == null &&
        !app.instanceAdminOverviewLoading) {
      unawaited(app.loadInstanceAdminOverview());
    }
    if (!app.isInstanceAdmin) return;
    if (app.instanceAdminPushHealth == null &&
        !app.instanceAdminPushHealthLoading) {
      unawaited(app.loadInstanceAdminPushHealth());
    }
    if (app.instanceAdminMetricsCredentialStatus == null &&
        !app.instanceAdminMetricsCredentialLoading) {
      unawaited(app.loadInstanceAdminMetricsCredential());
    }
  },
  builder: (_, app) => SettingsCards(
    children: [
      _InstanceAdminOverviewCard(app: app),
      if (app.isInstanceAdmin) ...[
        _InstanceAdminPushHealthCard(app: app),
        _InstanceAdminMetricsCredentialCard(app: app),
      ],
    ],
  ),
);

class _InstanceAdminPushHealthCard extends StatelessWidget {
  const _InstanceAdminPushHealthCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final health = app.instanceAdminPushHealth;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.pushProviderHealth,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (app.instanceAdminPushHealthLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.readingPushServiceStatus),
            ],
            if (app.instanceAdminPushHealthError case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                label: context.l10n.couldntLoadPushServiceStatus,
                child: Text(
                  context.l10n.couldntLoadPushServiceStatusError(error),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (health case final value?) ...[
              const SizedBox(height: 10),
              if (value.providers.isEmpty)
                Text(context.l10n.noPushProviderSnapshotIsAvailable)
              else
                for (final provider in value.providers) ...[
                  const SizedBox(height: 18),
                  Text(
                    _pushProviderLabel(provider.provider),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 5),
                  AdminLine(
                    label: context.l10n.providerAdapter,
                    value: provider.configured
                        ? context.l10n.adminConfigured
                        : context.l10n.notConfigured,
                  ),
                  AdminLine(
                    label: context.l10n.registeredEndpoints,
                    value: adminCount(provider.registeredEndpoints),
                  ),
                  AdminLine(
                    label: context.l10n.due,
                    value: adminCount(provider.due),
                  ),
                  AdminLine(
                    label: context.l10n.retryWaiting,
                    value: adminCount(provider.retryWaiting),
                  ),
                  AdminLine(
                    label: context.l10n.leased,
                    value: adminCount(provider.leased),
                  ),
                  AdminLine(
                    label: context.l10n.deadLettered,
                    value: adminCount(provider.deadLettered),
                  ),
                  if (provider.deliveryResultsAvailable) ...[
                    AdminLine(
                      label: context.l10n.acceptedByAdapter7UtcDays,
                      value: adminCount(provider.deliveryResults.accepted),
                    ),
                    AdminLine(
                      label: context.l10n.invalidToken7UtcDays,
                      value: adminCount(provider.deliveryResults.invalidToken),
                    ),
                    AdminLine(
                      label: context.l10n.retryableFailure7UtcDays,
                      value: adminCount(
                        provider.deliveryResults.retryableFailure,
                      ),
                    ),
                  ] else
                    Text(context.l10n.deliveryHistoryIsUnavailableOnThis),
                ],
              const SizedBox(height: 8),
              if (value.deliveryWindowAvailable)
                AdminLine(
                  label: context.l10n.deliveryWindowUtc,
                  value:
                      '${_utcDay(context, value.deliveryStartDateUtc)} – '
                      '${_utcDay(context, value.deliveryEndDateUtc)}',
                ),
              AdminLine(
                label: context.l10n.snapshotGenerated,
                value: adminDate(context, value.generatedAt, time: true),
              ),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const ValueKey('admin_push_health_load'),
              onPressed: app.instanceAdminPushHealthLoading
                  ? null
                  : () => unawaited(app.loadInstanceAdminPushHealth()),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                health == null
                    ? context.l10n.loadPushHealth
                    : context.l10n.refreshPushHealth,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A UTC calendar day, written for the language on screen without moving it
/// to local time.
String _utcDay(BuildContext context, String day) {
  final date = DateTime.tryParse(day);
  return date == null
      ? day
      : DateFormat.yMMMd(context.l10n.localeName).format(date);
}

String _pushProviderLabel(String provider) => switch (provider) {
  'apns' => 'APNs',
  'fcm_v1' => 'FCM HTTP v1',
  _ => currentL10n.unknownPushProvider,
};

class _InstanceAdminOverviewCard extends StatelessWidget {
  const _InstanceAdminOverviewCard({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final overview = app.instanceAdminOverview;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.instanceAdminOverview,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (app.instanceAdminOverviewLoading) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 7),
              Text(context.l10n.readingInstanceOverview),
            ],
            if (app.instanceAdminOverviewError case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                label: context.l10n.couldntLoadInstanceOverview,
                child: Text(
                  context.l10n.couldntLoadInstanceOverviewError(error),
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (overview case final value?) ...[
              const SizedBox(height: 10),
              // Database encryption at rest (absent on older servers).
              DatabaseEncryptionStatus(
                databaseEncryption: value.databaseEncryption,
              ),
              AdminLine(
                label: context.l10n.instanceId,
                value: value.instanceId,
                id: true,
              ),
              AdminLine(
                label: context.l10n.serverSpaceId,
                value: value.serverSpaceId,
                id: true,
              ),
              AdminLine(
                label: context.l10n.generation,
                value: value.generation,
                id: true,
              ),
              AdminLine(
                label: context.l10n.protocolVersion,
                value: 'v${value.protocolVersion}',
              ),
              const SizedBox(height: 20),
              AdminLine(
                label: context.l10n.accounts,
                value: context.l10n.adminAccountCounts(
                  adminCount(value.accountsTotal),
                  adminCount(value.accountsActive),
                  adminCount(value.accountsDisabled),
                  adminCount(value.accountsDeleting),
                ),
              ),
              AdminLine(
                label: context.l10n.devicesActive,
                value: adminCount(value.devicesActive),
              ),
              AdminLine(
                label: context.l10n.vaults,
                value: context.l10n.adminVaultCountLine(
                  adminCount(value.vaultsActive),
                  adminCount(value.vaultsDeleting),
                ),
              ),
              AdminLine(
                label: context.l10n.storedData,
                value: context.l10n.adminStorageLine(
                  adminBytes(value.storedBytes),
                  adminBytes(value.reservedUploadBytes),
                  adminBytes(value.vaultQuotaBytes),
                ),
              ),
              const SizedBox(height: 20),
              if (value.relayEnabled case final enabled?)
                AdminLine(
                  label: context.l10n.sshRelay,
                  value: enabled ? context.l10n.enabled : context.l10n.disabled,
                ),
              if (value.relayMaxConnectionsPerUser case final limit?)
                AdminLine(
                  label: context.l10n.maxRelayConnectionsPerUser,
                  value: adminCount(limit),
                ),
              AdminLine(
                label: context.l10n.generatedAt,
                value: adminDate(context, value.generatedAt, time: true),
              ),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: app.instanceAdminOverviewLoading
                  ? null
                  : () => unawaited(app.loadInstanceAdminOverview()),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                overview == null
                    ? context.l10n.loadOverview
                    : context.l10n.refreshOverview,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstanceAdminMetricsCredentialCard extends StatelessWidget {
  const _InstanceAdminMetricsCredentialCard({required this.app});

  final AppController app;

  Future<void> _rotate(BuildContext context) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.rotatePrometheusScrapeCredential),
        content: Text(
          context.l10n.rotationImmediatelyInvalidatesTheCurrentCredential,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('admin-metrics-credential-confirm-rotate'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.rotateCredential),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final rotated = await app.rotateInstanceAdminMetricsCredential();
    if (!rotated || !context.mounted) return;
    try {
      await showAppDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(context.l10n.saveThisCredentialNow),
          content: ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              final credential = app.instanceAdminMetricsCredentialOneTimeValue;
              if (credential == null) {
                return Text(context.l10n.theCredentialIsNoLongerAvailable);
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.l10n.addThisValueAsTheBearer),
                  const SizedBox(height: 12),
                  Semantics(
                    label: context.l10n.oneTimePrometheusScrapeCredential,
                    value: credential,
                    readOnly: true,
                    child: SelectableText(
                      credential,
                      key: const ValueKey('admin-metrics-credential-value'),
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(context.l10n.ifCopyingIsUnavailableSelectThe),
                  const SizedBox(height: 12),
                  Builder(
                    builder: (context) {
                      var copied = false;
                      var copyFailed = false;
                      var copyAttempt = 0;
                      return StatefulBuilder(
                        builder: (context, setDialogState) =>
                            OutlinedButton.icon(
                              key: const ValueKey(
                                'admin-metrics-credential-copy',
                              ),
                              onPressed: () async {
                                final attempt = ++copyAttempt;
                                setDialogState(() {
                                  copied = false;
                                  copyFailed = false;
                                });
                                try {
                                  SensitiveClipboard.markSecret(credential);
                                  await Clipboard.setData(
                                    ClipboardData(text: credential),
                                  ).timeout(const Duration(seconds: 5));
                                  if (context.mounted &&
                                      attempt == copyAttempt) {
                                    setDialogState(() => copied = true);
                                  }
                                } catch (_) {
                                  if (context.mounted &&
                                      attempt == copyAttempt) {
                                    setDialogState(() => copyFailed = true);
                                  }
                                }
                              },
                              icon: const Icon(Icons.copy_rounded),
                              label: Semantics(
                                key: const ValueKey(
                                  'admin-metrics-credential-copy-status',
                                ),
                                liveRegion: copyFailed,
                                child: Text(
                                  copied
                                      ? context.l10n.copied
                                      : copyFailed
                                      ? context
                                            .l10n
                                            .copyFailedSelectTheValueManually
                                      : context.l10n.copyCredential,
                                ),
                              ),
                            ),
                      );
                    },
                  ),
                ],
              );
            },
          ),
          actions: [
            FilledButton(
              key: const ValueKey('admin-metrics-credential-saved'),
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.iveSavedIt),
            ),
          ],
        ),
      );
    } finally {
      app.clearInstanceAdminMetricsCredentialOneTimeValue();
    }
  }

  Future<void> _revoke(BuildContext context) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.revokePrometheusScrapeCredential),
        content: Text(context.l10n.prometheusRequestsUsingThisCredentialWill),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('admin-metrics-credential-confirm-revoke'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.revokeCredential),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await app.revokeInstanceAdminMetricsCredential();
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = app.instanceAdminMetricsCredentialStatus;
    final busy =
        app.instanceAdminMetricsCredentialLoading ||
        app.instanceAdminMetricsCredentialSaving;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.prometheusScrapeCredential,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (app.instanceAdminMetricsCredentialLoading ||
                app.instanceAdminMetricsCredentialSaving) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (status case final value?) ...[
              const SizedBox(height: 10),
              AdminLine(
                label: context.l10n.credentialStatus,
                value: value.active
                    ? context.l10n.adminPanelAccountStatusActive
                    : context.l10n.noActiveCredential,
              ),
              if (value.updatedAt case final updatedAt?)
                AdminLine(
                  label: context.l10n.lastChanged,
                  value: adminDate(context, updatedAt, time: true),
                ),
            ],
            if (app.instanceAdminMetricsCredentialError case final error?) ...[
              const SizedBox(height: 9),
              Semantics(
                label: error,
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
            ],
            if (app.instanceAdminMetricsCredentialNotice
                case final notice?) ...[
              const SizedBox(height: 9),
              Semantics(
                label: notice,
                liveRegion: true,
                child: Text(
                  notice,
                  style: TextStyle(color: context.palette.lime),
                ),
              ),
            ],
            const SizedBox(height: 10),
            SettingsActions(
              children: [
                FilledButton.icon(
                  key: const ValueKey('admin-metrics-credential-rotate'),
                  onPressed: busy ? null : () => _rotate(context),
                  icon: const Icon(Icons.key_rounded),
                  label: Text(
                    app.instanceAdminMetricsCredentialSaving
                        ? 'Rotating…'
                        : status?.active == true
                        ? context.l10n.rotateCredential
                        : context.l10n.createCredential,
                  ),
                ),
                if (status?.active == true)
                  OutlinedButton.icon(
                    key: const ValueKey('admin-metrics-credential-revoke'),
                    onPressed: busy ? null : () => _revoke(context),
                    icon: const Icon(Icons.key_off_rounded),
                    label: Text(context.l10n.revokeCredential),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('admin-metrics-credential-load'),
                  onPressed: busy
                      ? null
                      : () =>
                            unawaited(app.loadInstanceAdminMetricsCredential()),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(
                    status == null
                        ? context.l10n.loadStatus
                        : context.l10n.refreshStatus,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
