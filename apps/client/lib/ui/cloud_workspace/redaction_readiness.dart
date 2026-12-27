import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/device_redaction_capability.dart';
import '../../l10n/l10n.dart';
import '../app_theme.dart';
import '../page_kit.dart';
import 'page_widgets.dart';

Future<void> _refreshVaultReadinessFromUi(AppController app) async {
  try {
    await app.refreshVaultDeviceRows(recoverCurrentDevice: true);
  } catch (_) {
    // AppController retains a safe, user-facing refresh error for the panel.
  }
}

class VaultRedactionReadinessPanel extends StatelessWidget {
  const VaultRedactionReadinessPanel({
    super.key,
    required this.app,
    this.compact = false,
    this.showReviewDevices = false,
  });

  final AppController app;
  final bool compact;
  final bool showReviewDevices;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final devices = app.activeVaultDeviceRows
        .where(
          (device) =>
              device['status'] == 'active' &&
              device['membership_status'] == 'active',
        )
        .toList(growable: false);
    final readiness = devices
        .map(
          (device) => (
            device: device,
            status: DeviceRedactionReadiness.fromVaultDeviceRow(
              device,
              crypto: app.crypto,
            ),
          ),
        )
        .toList(growable: false);
    final readyCount = readiness
        .where(
          (item) => item.status.status == DeviceRedactionReadinessStatus.ready,
        )
        .length;
    final blockers = readiness
        .where((item) => item.status.blocksPurge)
        .toList(growable: false);
    final shownDevices = compact ? blockers.take(3).toList() : readiness;
    final cardKey = showReviewDevices
        ? const ValueKey('recycle_bin_redaction_readiness')
        : const ValueKey('vault_redaction_readiness_section');
    final tone = blockers.isEmpty ? palette.teal : palette.orange;

    return PagePanel(
      key: cardKey,
      icon: Icons.verified_user_outlined,
      title: context.l10n.redactionReadiness,
      trailing: app.vaultDeviceRowsLoading
          ? const Padding(
              padding: EdgeInsets.only(top: 1),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : readiness.isEmpty
          ? null
          : CountTag(
              label: context.l10n.devicesReadyFraction(
                readyCount,
                readiness.length,
              ),
              tone: tone,
            ),
      children: [
        Text(
          readiness.isEmpty
              ? context.l10n.noActiveVaultDeviceReportsAre
              : context.l10n.devicesReadinessSummary(
                  readyCount,
                  readiness.length,
                  blockers.length,
                ),
          key: const ValueKey('vault_redaction_readiness_summary'),
          style: TextStyle(color: palette.muted, fontSize: 12, height: 1.5),
        ),
        if (readiness.isNotEmpty) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: readyCount / readiness.length,
              minHeight: 6,
              color: tone,
              backgroundColor: palette.fill,
            ),
          ),
        ],
        if (app.vaultDeviceRowsError case final error?) ...[
          const SizedBox(height: 8),
          Text(
            error,
            key: const ValueKey('vault_redaction_readiness_error'),
            style: TextStyle(color: palette.red, fontSize: 12, height: 1.45),
          ),
        ],
        if (shownDevices.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (final item in shownDevices)
            _VaultRedactionDeviceReadinessRow(
              app: app,
              device: item.device,
              readiness: item.status,
            ),
          if (compact && blockers.length > shownDevices.length)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                context.l10n.valuevalueMoreDeviceSNeedReview(
                  blockers.length - shownDevices.length,
                ),
                style: TextStyle(color: palette.muted, fontSize: 11.5),
              ),
            ),
        ] else if (!app.vaultDeviceRowsLoading &&
            app.vaultDeviceRowsError == null &&
            readiness.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.check_circle_outline, size: 16, color: palette.lime),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.l10n.allActiveVaultDevicesReportSupport,
                  style: TextStyle(
                    color: palette.lime,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('vault_redaction_readiness_refresh'),
              onPressed: app.vaultDeviceRowsLoading
                  ? null
                  : () => unawaited(_refreshVaultReadinessFromUi(app)),
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: Text(context.l10n.refreshReadiness),
            ),
            if (showReviewDevices)
              TextButton.icon(
                key: const ValueKey('recycle_bin_review_trusted_devices'),
                onPressed: () {
                  Navigator.of(context).pop();
                  app.showWorkspacePage(WorkspacePage.devices);
                },
                icon: const Icon(Icons.devices_outlined, size: 17),
                label: Text(context.l10n.reviewTrustedDevices),
              ),
          ],
        ),
      ],
    );
  }
}

String _redactionReadinessLabel(
  BuildContext context,
  DeviceRedactionReadinessStatus status,
) => switch (status) {
  DeviceRedactionReadinessStatus.ready => context.l10n.devicesReadinessReady,
  DeviceRedactionReadinessStatus.missing =>
    context.l10n.devicesReadinessMissing,
  DeviceRedactionReadinessStatus.invalidated =>
    context.l10n.devicesReadinessInvalidated,
  DeviceRedactionReadinessStatus.unverifiable =>
    context.l10n.devicesReadinessUnverifiable,
  DeviceRedactionReadinessStatus.unsupported =>
    context.l10n.devicesReadinessUnsupported,
};

class _VaultRedactionDeviceReadinessRow extends StatelessWidget {
  const _VaultRedactionDeviceReadinessRow({
    required this.app,
    required this.device,
    required this.readiness,
  });

  final AppController app;
  final Map<String, dynamic> device;
  final DeviceRedactionReadiness readiness;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final deviceId = device['device_id'] as String? ?? '';
    final resolved = deviceId.isEmpty ? null : app.deviceDisplayName(deviceId);
    final rawName = (device['name'] as String?)?.trim();
    final name =
        resolved ??
        (rawName != null && rawName.isNotEmpty
            ? rawName
            : context.l10n.unnamedDevice);
    final shortId = deviceId.length >= 8 ? deviceId.substring(0, 8) : 'unknown';
    final statusColor = switch (readiness.status) {
      DeviceRedactionReadinessStatus.ready => palette.teal,
      DeviceRedactionReadinessStatus.missing ||
      DeviceRedactionReadinessStatus.invalidated ||
      DeviceRedactionReadinessStatus.unsupported => palette.orange,
      DeviceRedactionReadinessStatus.unverifiable => palette.red,
    };
    final statusLabel = _redactionReadinessLabel(context, readiness.status);
    return Semantics(
      key: ValueKey('vault_redaction_device-$deviceId'),
      container: true,
      label: context.l10n.vaultDeviceNameStatuslabel(name, statusLabel),
      // Rows of the panel are told apart by rhythm, not by rules.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Wrap(
          spacing: 10,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: name,
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: palette.text,
                    ),
                  ),
                  TextSpan(
                    text: ' · $shortId',
                    style: TextStyle(
                      color: palette.hint,
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
              style: const TextStyle(fontSize: 12.5, height: 1.4),
            ),
            WrapStatusChip(label: statusLabel, tone: statusColor),
          ],
        ),
      ),
    );
  }
}
