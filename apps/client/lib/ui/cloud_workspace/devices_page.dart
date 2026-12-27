import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../app_controller.dart';
import '../../crypto/vault_crypto.dart';
import '../../l10n/l10n.dart';
import '../admin_table.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../ios_native/ios_native.dart';
import '../page_kit.dart';
import '../surfaces.dart';
import '../workspace_details.dart';
import '../workspace_widgets.dart';
import 'activity_labels.dart';
import 'page_widgets.dart';
import 'redaction_readiness.dart';

Future<void> _refreshDevicesFromUi(AppController app) async {
  try {
    await app.refreshDevices();
  } catch (_) {
    // AppController has already reported the refresh error to the UI.
  }
}

class CloudDevicesPage extends StatelessWidget {
  const CloudDevicesPage({super.key, required this.app});
  final AppController app;

  Widget _deviceList(BuildContext context) {
    final palette = context.palette;
    bool revoked(Map<String, dynamic> device) =>
        _trustedDeviceStatus(device['status']) == _TrustedDeviceStatus.revoked;
    final activeCount = app.devices
        .where(
          (device) =>
              _trustedDeviceStatus(device['status']) ==
              _TrustedDeviceStatus.active,
        )
        .length;
    // This device first, then the others, the most recently used first.
    DateTime used(Map<String, dynamic> device) =>
        _deviceTimestamp(device['last_active_at']) ??
        _deviceTimestamp(device['created_at']) ??
        DateTime(0);
    int order(Map<String, dynamic> a, Map<String, dynamic> b) {
      final self = app.identity?.deviceId;
      if (a['device_id'] == self) return -1;
      if (b['device_id'] == self) return 1;
      return used(b).compareTo(used(a));
    }

    final listed = app.devices.where((d) => !revoked(d)).toList()..sort(order);
    final removed = app.devices.where(revoked).toList()..sort(order);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      context.l10n.accountDevices,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                    if (activeCount > 0)
                      CountTag(
                        label: context.l10n.devicesActiveCount(activeCount),
                        tone: palette.teal,
                      ),
                  ],
                ),
              ),
              if (app.devices.isNotEmpty)
                IconButton(
                  tooltip: context.l10n.refreshDevices,
                  onPressed: () => _refreshDevicesFromUi(app),
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
        ),
        if (app.devices.isEmpty)
          _DevicesEmptyRow(
            title: context.l10n.noDeviceListLoaded,
            action: OutlinedButton.icon(
              onPressed: () => _refreshDevicesFromUi(app),
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.l10n.refreshDevices),
            ),
          )
        else ...[
          for (var i = 0; i < listed.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _TrustedDeviceTile(app: app, device: listed[i]),
          ],
          if (removed.isNotEmpty) ...[
            const SizedBox(height: 8),
            _RevokedDevices(app: app, devices: removed),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (isIosPhone(context)) {
      final canApprove = app.activeVault == null || app.activeVault!.canWrite;
      return IosLargeTitlePage(
        title: context.l10n.trustedDevices,
        largeTitle: false,
        backLabel: context.l10n.settings,
        onRefresh: () => _refreshDevicesFromUi(app),
        slivers: [
          SliverToBoxAdapter(
            child: IosListSection(
              children: [
                IosListActionRow(
                  icon: Icons.person_add_alt_1_rounded,
                  label: context.l10n.approveEnrollment,
                  onTap: canApprove ? () => _approveDevice(context, app) : null,
                ),
              ],
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionMargin,
              ),
              child: _deviceList(context),
            ),
          ),
          if (app.activeVault != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(IosMetrics.sectionMargin),
                child: VaultRedactionReadinessPanel(app: app),
              ),
            ),
        ],
      );
    }
    final approve = app.activeVault == null
        ? FilledButton.icon(
            onPressed: () => _approveDevice(context, app),
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(context.l10n.approveEnrollment),
          )
        : FilledButton.icon(
            onPressed: app.activeVault?.canWrite == true
                ? () => _approveDevice(context, app)
                : null,
            icon: const Icon(Icons.person_add_alt_1_outlined),
            label: Text(context.l10n.approveEnrollment),
          );
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(title: context.l10n.trustedDevices, actions: [approve]),
          const SizedBox(height: 22),
          LayoutBuilder(
            builder: (context, box) {
              final list = _deviceList(context);
              if (app.activeVault == null) return list;
              final readiness = VaultRedactionReadinessPanel(app: app);
              if (box.maxWidth < 1000) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [list, const SizedBox(height: 24), readiness],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 7, child: list),
                  const SizedBox(width: 20),
                  Expanded(flex: 5, child: readiness),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// "No devices loaded" row with the action that loads them.
class _DevicesEmptyRow extends StatelessWidget {
  const _DevicesEmptyRow({required this.title, required this.action});

  final String title;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: workspaceBlockFill(context),
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: palette.teal.withValues(alpha: .12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.devices_other_outlined,
                size: 18,
                color: palette.teal,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 10),
                  action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One account device: name, platform and last activity, with what can be done
/// with it. Ids and key fingerprints are in [_DeviceDetailsDialog].
class _TrustedDeviceTile extends StatelessWidget {
  const _TrustedDeviceTile({required this.app, required this.device});

  final AppController app;
  final Map<String, dynamic> device;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final id = device['device_id'] as String? ?? 'unknown';
    final current = id == app.identity?.deviceId;
    final status = _trustedDeviceStatus(device['status']);
    final signedIn = device['signed_in'];
    final platform = deviceActivityPlatform(device);
    final name = deviceActivityDisplayName(l10n, device);
    final revokedAt = _deviceTimestamp(device['revoked_at']);
    final lastActive = _deviceTimestamp(device['last_active_at']);
    final createdAt = _deviceTimestamp(device['created_at']);
    final dateFormat = DateFormat.yMMMd(l10n.localeName).add_jm();
    final active = status == _TrustedDeviceStatus.active;
    final tone = current
        ? palette.lime
        : active
        ? palette.teal
        : palette.muted;
    final blockRadius = workspaceBlockRadius(context);
    final cardFill = workspaceBlockFill(context);

    final about = [
      ?_devicePlatformName(platform),
      if (active && signedIn == false) l10n.signedOut,
      if (revokedAt != null)
        l10n.revokedFormat2(dateFormat.format(revokedAt))
      else if (lastActive != null)
        l10n.devicesLastActive(dateFormat.format(lastActive))
      else if (createdAt != null)
        l10n.createdFormat(dateFormat.format(createdAt)),
    ].join(' · ');

    // A finger keeps the full tap target.
    final buttonDensity = AppDensity.of(context).isCompact
        ? VisualDensity.compact
        : null;
    final actions = <Widget>[
      if (!current && active && signedIn == true)
        Tooltip(
          message: l10n.signOutDevice,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: buttonDensity),
            onPressed: () => _signOutDevice(context, app, id, name),
            icon: const Icon(Icons.logout_rounded, size: 16),
            label: Text(l10n.devicesSignOutAction),
          ),
        ),
      if (!current && active)
        Tooltip(
          message: l10n.revokeDevice,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              visualDensity: buttonDensity,
              foregroundColor: palette.red,
            ),
            onPressed: () async {
              if (await _confirmRevokeDevice(context, name) != true) {
                return;
              }
              try {
                await app.revokeDevice(id);
              } catch (error) {
                if (context.mounted) {
                  showWorkspaceNotice(
                    context,
                    app.friendlyError(error),
                    error: true,
                  );
                }
              }
            },
            icon: const Icon(Icons.block_rounded, size: 16),
            label: Text(l10n.devicesRevokeAction),
          ),
        ),
    ];
    final details = IconButton(
      key: ValueKey('device_details_$id'),
      tooltip: l10n.devicesDetails,
      onPressed: () => showAppDialog<void>(
        context: context,
        builder: (_) => _DeviceDetailsDialog(app: app, device: device),
      ),
      icon: const Icon(Icons.info_outline_rounded),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: current
            ? palette.tinted(palette.lime, base: cardFill)
            : cardFill,
        borderRadius: BorderRadius.circular(blockRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 11, 9, 11),
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 540;
            final header = Row(
              children: [
                // A narrow phone needs the width for the name.
                if (box.maxWidth >= 260) ...[
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: .13),
                      // 13px in from the card's corner.
                      borderRadius: BorderRadius.circular(
                        concentricRadius(
                          blockRadius,
                          13,
                          floor: AppDensity.of(context).radiusSm,
                        ),
                      ),
                    ),
                    child: Icon(
                      _devicePlatformIcon(platform),
                      color: tone,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                              color: active ? palette.text : palette.muted,
                            ),
                          ),
                          if (current)
                            Semantics(
                              container: true,
                              label: l10n.currentDevice,
                              child: ExcludeSemantics(
                                child: CountTag(
                                  label: l10n.devicesThisDevice,
                                  tone: palette.lime,
                                ),
                              ),
                            ),
                          if (status == _TrustedDeviceStatus.unknown)
                            WrapStatusChip(
                              label: l10n.devicesStatusUnknown,
                              tone: palette.muted,
                            ),
                        ],
                      ),
                      if (about.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          about,
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
                if (wide)
                  for (final action in actions) ...[
                    const SizedBox(width: 8),
                    action,
                  ],
                const SizedBox(width: 4),
                details,
              ],
            );
            if (wide || actions.isEmpty) return header;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: actions),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Revoked devices: one closed row with their number, opened on demand.
class _RevokedDevices extends StatefulWidget {
  const _RevokedDevices({required this.app, required this.devices});

  final AppController app;
  final List<Map<String, dynamic>> devices;

  @override
  State<_RevokedDevices> createState() => _RevokedDevicesState();
}

class _RevokedDevicesState extends State<_RevokedDevices> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: workspaceBlockFill(context),
          borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            button: true,
            expanded: _open,
            child: InkWell(
              key: const ValueKey('devices_revoked_toggle'),
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 14, 13, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.devicesRevokedCount(widget.devices.length),
                        style: TextStyle(color: palette.muted, fontSize: 13),
                      ),
                    ),
                    Icon(
                      _open
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: palette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_open)
          for (final device in widget.devices) ...[
            const SizedBox(height: 8),
            _TrustedDeviceTile(app: widget.app, device: device),
          ],
      ],
    );
  }
}

/// What identifies a device, each value with a copy button.
class _DeviceDetailsDialog extends StatelessWidget {
  const _DeviceDetailsDialog({required this.app, required this.device});

  final AppController app;
  final Map<String, dynamic> device;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final dateFormat = DateFormat.yMMMd(l10n.localeName).add_jm();
    final createdAt = _deviceTimestamp(device['created_at']);
    final lastActive = _deviceTimestamp(device['last_active_at']);
    final revokedAt = _deviceTimestamp(device['revoked_at']);
    final activity = device['activity'] as Map<String, dynamic>?;
    final muted = TextStyle(color: palette.muted, fontSize: 12, height: 1.6);
    return AlertDialog(
      scrollable: true,
      title: Text(deviceActivityDisplayName(l10n, device)),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (createdAt != null)
              Text(
                l10n.createdFormat(dateFormat.format(createdAt)),
                style: muted,
              ),
            if (lastActive != null)
              Text(
                l10n.devicesLastActive(dateFormat.format(lastActive)),
                style: muted,
              ),
            if (revokedAt != null)
              Text(
                l10n.revokedFormat2(dateFormat.format(revokedAt)),
                style: muted,
              ),
            const SizedBox(height: 8),
            _CopyableValue(
              label: l10n.deviceId,
              value: Future.value('${device['device_id']}'),
            ),
            for (final (label, key) in [
              (l10n.signingKeyFingerprint, 'signing_public_key'),
              (l10n.encryptionKeyFingerprint, 'encryption_public_key'),
            ])
              if (device[key] case final String encoded)
                _CopyableValue(
                  label: label,
                  value: app.publicKeyFingerprint(encoded),
                ),
            if (deviceActivityPlatform(device) == 'web') ...[
              const SizedBox(height: 8),
              _browserDeviceActivity(context, activity!),
            ],
            const SizedBox(height: 8),
            _deviceCapabilitySummary(context, app, device),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}

class _CopyableValue extends StatefulWidget {
  const _CopyableValue({required this.label, required this.value});

  final String label;
  final Future<String> value;

  @override
  State<_CopyableValue> createState() => _CopyableValueState();
}

class _CopyableValueState extends State<_CopyableValue> {
  // Kept: a rebuild of the dialog must not compute the fingerprint again.
  late final Future<String> _value = widget.value;

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _value,
    builder: (context, snapshot) {
      final value = snapshot.data;
      return Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.label,
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 11,
                    ),
                  ),
                  SelectableText(
                    value ?? '—',
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: '${context.l10n.copy} · ${widget.label}',
            onPressed: value == null
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (context.mounted) {
                      showWorkspaceNotice(context, context.l10n.copied);
                    }
                  },
            icon: const Icon(Icons.copy_rounded, size: 18),
          ),
        ],
      );
    },
  );
}

/// A browser is named as such, so it needs no platform beside its name.
String? _devicePlatformName(String? platform) => switch (platform) {
  'windows' => 'Windows',
  'macos' => 'macOS',
  'linux' => 'Linux',
  'android' => 'Android',
  'ios' => 'iOS',
  _ => null,
};

IconData _devicePlatformIcon(String? platform) => switch (platform) {
  'web' => Icons.language_rounded,
  'ios' || 'android' => Icons.smartphone_rounded,
  'windows' || 'macos' || 'linux' => Icons.computer_rounded,
  _ => Icons.devices_rounded,
};

Widget _browserDeviceActivity(
  BuildContext context,
  Map<String, dynamic> activity,
) {
  final agent = activity['user_agent'] as String?;
  final lastIp = activity['last_ip'] as String?;
  final history =
      (activity['ip_history'] as List?)?.whereType<String>() ??
      const <String>[];
  final style = TextStyle(
    color: context.palette.muted,
    fontSize: 11.5,
    height: 1.5,
  );
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (agent != null) Text(agent, style: style),
        if (lastIp != null)
          Text(context.l10n.browserLastIp(lastIp), style: style),
        if (history.isNotEmpty)
          Text(
            context.l10n.browserPreviousIps(history.join(', ')),
            style: style,
          ),
      ],
    ),
  );
}

Widget _deviceCapabilitySummary(
  BuildContext context,
  AppController app,
  Map<String, dynamic> device,
) {
  final textStyle = TextStyle(
    color: context.palette.muted,
    fontSize: 11,
    height: 1.45,
  );
  final rawReport = device['capability_report'];
  if (rawReport == null) {
    return Text(currentL10n.compatibilityReportNotReported, style: textStyle);
  }

  try {
    final accountId = app.session?.accountId;
    final deviceId = device['device_id'];
    final signingKeyText = device['signing_public_key'];
    if (accountId == null ||
        deviceId is! String ||
        signingKeyText is! String ||
        rawReport is! Map) {
      throw FormatException(currentL10n.deviceCompatibilityReportIsInvalid);
    }
    final signingKey = decodeBase64Url(signingKeyText);
    if (signingKey.length != 32 ||
        encodeBase64Url(signingKey) != signingKeyText) {
      throw FormatException(currentL10n.deviceCapabilitySignerIsInvalid);
    }
    final verified = app.crypto.verifyDeviceCapabilityReport(
      report: Map<String, dynamic>.from(rawReport),
      expectedAccountId: accountId,
      expectedDeviceId: deviceId,
      signingPublicKey: signingKey,
    );
    final attachmentVersions = verified.hostAttachmentManifestVersions.join(
      ', ',
    );
    return Text(
      currentL10n.verifiedCapabilitiesReportRevisionRevisionRecord(
        verified.revision,
        verified.maxRecordSchema,
        attachmentVersions,
        adminBytes(verified.maxAttachmentBytes),
      ),
      style: textStyle,
    );
  } on Object {
    return Text(
      currentL10n.compatibilityReportUnverifiedDetailsHidden,
      style: TextStyle(color: context.palette.red, fontSize: 11, height: 1.45),
    );
  }
}

enum _TrustedDeviceStatus { active, revoked, unknown }

_TrustedDeviceStatus _trustedDeviceStatus(Object? value) =>
    switch (value?.toString().toLowerCase()) {
      'active' => _TrustedDeviceStatus.active,
      'revoked' => _TrustedDeviceStatus.revoked,
      _ => _TrustedDeviceStatus.unknown,
    };

DateTime? _deviceTimestamp(Object? value) {
  if (value is! String) return null;
  return DateTime.tryParse(value)?.toLocal();
}

Future<void> _signOutDevice(
  BuildContext context,
  AppController app,
  String id,
  String name,
) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.signOutDeviceTitle),
      content: Text(context.l10n.signOutDeviceDescription(name)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.l10n.signOutDevice),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  try {
    await app.signOutDevice(id);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

Future<bool?> _confirmRevokeDevice(BuildContext context, String name) =>
    showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.revokeDevice2),
        content: Text(context.l10n.nameWillLoseAccountAccessAnd(name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: context.palette.red),
            child: Text(context.l10n.revokeDevice),
          ),
        ],
      ),
    );

Future<void> _approveDevice(BuildContext context, AppController app) async {
  final enrollment = TextEditingController();
  Map<String, dynamic>? target;
  final response = await showAppDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(
          target == null
              ? context.l10n.reviewDeviceEnrollment
              : context.l10n.approveValuevalue(
                  '${target!['name'] ?? context.l10n.unnamedDevice}',
                ),
        ),
        content: SizedBox(
          width: appDialogWidth(context, 540),
          child: target == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: enrollment,
                      minLines: 6,
                      maxLines: 11,
                      decoration: InputDecoration(
                        labelText: context.l10n.enrollmentJson,
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DetailLine(
                      label: context.l10n.newDevice,
                      value:
                          target!['name'] as String? ??
                          context.l10n.unnamedDevice,
                    ),
                    DetailLine(
                      label: context.l10n.deviceId,
                      value: target!['device_id'] as String? ?? '—',
                    ),
                    const SizedBox(height: 7),
                    Text(
                      context.l10n.signingKeyFingerprint,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                    PublicFingerprint(
                      app: app,
                      encodedKey: target!['signing_public_key'] as String?,
                      color: context.palette.lime,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      context.l10n.encryptionKeyFingerprint,
                      style: TextStyle(
                        color: context.palette.muted,
                        fontSize: 11,
                      ),
                    ),
                    PublicFingerprint(
                      app: app,
                      encodedKey: target!['encryption_public_key'] as String?,
                      color: context.palette.teal,
                    ),
                    const SizedBox(height: 13),
                    WorkspaceWarning(
                      text: context.l10n.byApprovingThisActiveMemberDevice,
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.cancel2),
          ),
          if (target != null)
            TextButton(
              onPressed: () => setDialogState(() => target = null),
              child: Text(context.l10n.back),
            ),
          if (target == null)
            FilledButton(
              onPressed: () {
                try {
                  final decoded = jsonDecode(enrollment.text);
                  if (decoded is! Map<String, dynamic> ||
                      decoded['format'] != 'atermius-device-enrollment-v1' ||
                      decoded['device'] is! Map) {
                    throw FormatException(
                      context.l10n.enrollmentJsonIsNotValid,
                    );
                  }
                  if (decoded['account_id'] != app.account?.accountId) {
                    throw FormatException(
                      context.l10n.thisRequestBelongsToAnotherAccount,
                    );
                  }
                  setDialogState(
                    () => target = Map<String, dynamic>.from(
                      decoded['device'] as Map,
                    ),
                  );
                } catch (error) {
                  showWorkspaceNotice(
                    context,
                    app.friendlyError(error),
                    error: true,
                  );
                }
              },
              child: Text(context.l10n.reviewKeys),
            )
          else
            FilledButton.icon(
              onPressed: () async {
                try {
                  final approved = await app.approveDeviceEnrollment(
                    enrollment.text,
                  );
                  if (context.mounted) Navigator.pop(context, approved);
                } catch (error) {
                  if (context.mounted) {
                    showWorkspaceNotice(
                      context,
                      app.friendlyError(error),
                      error: true,
                    );
                  }
                }
              },
              icon: const Icon(Icons.verified_user_outlined, size: 17),
              label: Text(context.l10n.approveSealKeys),
            ),
        ],
      ),
    ),
  );
  enrollment.dispose();
  if (response == null || !context.mounted) return;
  final export = TextEditingController(text: response);
  await showAppDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.deviceApproved),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.copyThisResponseToTheNew),
            const SizedBox(height: 12),
            TextField(
              controller: export,
              readOnly: true,
              minLines: 5,
              maxLines: 9,
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: response));
            if (context.mounted) {
              showWorkspaceNotice(context, context.l10n.approvalJsonCopied);
            }
          },
          icon: const Icon(Icons.copy),
          label: Text(context.l10n.copy),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.done2),
        ),
      ],
    ),
  );
  export.dispose();
}
