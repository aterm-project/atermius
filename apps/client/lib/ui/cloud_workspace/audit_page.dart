import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/api_client.dart';
import '../../app_controller.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../ios_native/ios_native.dart';
import '../page_kit.dart';
import '../settings_controls.dart';
import '../surfaces.dart';
import '../workspace_widgets.dart';
import 'activity_labels.dart';
import 'page_widgets.dart';

class CloudAuditPage extends StatelessWidget {
  const CloudAuditPage({super.key, required this.app});

  final AppController app;

  Widget _scopeSwitcher(BuildContext context) => SizedBox(
    width: 292,
    child: SettingsSegments<AuditScope>(
      value: app.auditScope,
      enabled: !app.auditLoading,
      onChanged: app.selectAuditScope,
      options: [
        (
          value: AuditScope.account,
          key: const ValueKey('audit_scope_account'),
          label: context.l10n.account2,
          icon: Icons.person_outline,
        ),
        (
          value: AuditScope.activeVault,
          key: const ValueKey('audit_scope_vault'),
          label: context.l10n.currentVault3,
          icon: Icons.lock_outline,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final events = app.visibleAuditEvents;
    final vaultSelected = app.auditScope == AuditScope.activeVault;
    final cannotReadVault = vaultSelected && !app.canReadActiveVaultAudit;
    final hasUnfilteredEvents = app.auditPageEvents.isNotEmpty;
    final showEvents =
        app.auditError == null &&
        !(app.auditLoading && !hasUnfilteredEvents) &&
        events.isNotEmpty;
    // With nothing to page through both buttons would only be disabled, so
    // the bar is left out instead of floating under an empty state.
    final showPager = app.auditHasPrevious || app.auditHasMore || showEvents;
    final Widget content;
    if (app.auditError != null) {
      content = _AuditErrorPanel(app: app);
    } else if (app.auditLoading && !hasUnfilteredEvents) {
      content = _AuditFrame(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.l10n.readingAuditRecords,
                    style: TextStyle(fontSize: 13, color: palette.muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    } else if (events.isEmpty) {
      content = EmptyRow(
        icon: cannotReadVault
            ? Icons.admin_panel_settings_outlined
            : Icons.history_toggle_off_rounded,
        title: cannotReadVault
            ? context.l10n.yourCurrentRoleCantViewThe
            : app.auditHasMore
            ? context.l10n.noEventsInThisScopeOn
            : context.l10n.noAuditRecordsInTheCurrent,
        body: cannotReadVault
            ? context.l10n.accountEventsAreStillVisibleOnly
            : app.auditHasMore
            ? context.l10n.theServerPageContainsSeveralVisible
            : null,
      );
    } else {
      content = _AuditTimeline(
        app: app,
        events: events,
        footer: _AuditPager(app: app, count: events.length),
      );
    }
    final records = <Widget>[
      if (vaultSelected) ...[
        _AuditInlineNotice(
          icon: cannotReadVault
              ? Icons.info_outline_rounded
              : Icons.lock_outline_rounded,
          color: cannotReadVault ? palette.orange : palette.teal,
          text: cannotReadVault
              ? context.l10n.vaultScopedAuditIsAvailableOnly
              : context.l10n.showingEventsForCurrentvaultnameSwitchingThe(
                  app.currentVaultName,
                ),
        ),
        const SizedBox(height: 12),
      ],
      content,
      if (showPager && !showEvents) ...[
        const SizedBox(height: 10),
        _AuditFrame(
          children: [_AuditPager(app: app, count: events.length)],
        ),
      ],
    ];
    if (isIosPhone(context)) {
      return IosLargeTitlePage(
        title: context.l10n.auditRecords,
        largeTitle: false,
        backLabel: context.l10n.settings,
        onRefresh: app.auditLoading ? null : app.refreshAudit,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionMargin,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _scopeSwitcher(context),
                  const SizedBox(height: 16),
                  ...records,
                ],
              ),
            ),
          ),
        ],
      );
    }
    return SingleChildScrollView(
      padding: AppDensity.of(context).pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: context.l10n.auditRecords,
            actions: [
              _scopeSwitcher(context),
              OutlinedButton.icon(
                onPressed: app.auditLoading ? null : app.refreshAudit,
                icon: app.auditLoading
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
                label: Text(context.l10n.refresh),
              ),
            ],
          ),
          const SizedBox(height: 18),
          ...records,
        ],
      ),
    );
  }
}

/// The filled block the audit timeline, its loading row and a pager
/// without events sit on.
class _AuditFrame extends StatelessWidget {
  const _AuditFrame({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(workspaceBlockRadius(context));
    return DecoratedBox(
      decoration: BoxDecoration(
        color: workspaceBlockFill(context),
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

/// Events of the page grouped under one header per local day, newest
/// group first as the server orders them.
class _AuditTimeline extends StatelessWidget {
  const _AuditTimeline({
    required this.app,
    required this.events,
    required this.footer,
  });

  final AppController app;
  final List<AuditEvent> events;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final groups = <({DateTime day, List<AuditEvent> events})>[];
    for (final event in events) {
      final day = DateUtils.dateOnly(event.occurredAt.toLocal());
      if (groups.isEmpty || groups.last.day != day) {
        groups.add((day: day, events: [event]));
      } else {
        groups.last.events.add(event);
      }
    }
    // Day headers are tinted bands, so only events of one day keep a soft
    // separator between them.
    const divider = Divider(height: 1, thickness: 1);
    return _AuditFrame(
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          _AuditDayHeader(day: groups[g].day, events: groups[g].events),
          for (final (i, event) in groups[g].events.indexed) ...[
            if (i > 0) divider,
            _AuditEventCard(app: app, event: event),
          ],
        ],
        divider,
        footer,
      ],
    );
  }
}

class _AuditDayHeader extends StatelessWidget {
  const _AuditDayHeader({required this.day, required this.events});

  final DateTime day;
  final List<AuditEvent> events;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final today = DateUtils.dateOnly(DateTime.now());
    final label = day == today
        ? context.l10n.auditToday
        : day == DateTime(today.year, today.month, today.day - 1)
        ? context.l10n.auditYesterday
        : DateFormat.yMMMEd(context.l10n.localeName).format(day);
    final failed = events.where((event) => event.result == 'failure').length;
    return ColoredBox(
      color: palette.surfaceRaised.withValues(alpha: .55),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            Text(
              context.l10n.auditEventCount(events.length),
              style: TextStyle(fontSize: 11.5, color: palette.muted),
            ),
            if (failed > 0)
              CountTag(
                label: context.l10n.auditFailedCount(failed),
                tone: palette.red,
              ),
          ],
        ),
      ),
    );
  }
}

/// Icon of an audit action's family, chosen from the action code (never
/// from its label).
IconData _auditActionIcon(AuditEvent event) {
  final action = event.action;
  if (event.source == 'maintenance') return Icons.settings_suggest_outlined;
  if (action == 'auth.refresh_reuse_detected') return Icons.gpp_maybe_outlined;
  if (action.startsWith('auth.login') || action.startsWith('auth.mfa_login')) {
    return Icons.login_rounded;
  }
  if (action.startsWith('auth.logout')) return Icons.logout_rounded;
  if (action.startsWith('auth.mfa')) return Icons.phonelink_lock_outlined;
  if (action.startsWith('auth.password')) return Icons.password_rounded;
  if (action.startsWith('auth.account_recover')) {
    return Icons.health_and_safety_outlined;
  }
  if (action.startsWith('device.')) return Icons.devices_outlined;
  if (action.startsWith('relay.')) return Icons.swap_horiz_rounded;
  if (action.startsWith('remote_access.')) return Icons.devices_outlined;
  if (action.startsWith('vault.key')) return Icons.vpn_key_outlined;
  if (action.startsWith('vault.member') ||
      action.startsWith('vault.invitation') ||
      action.startsWith('vault.ownership')) {
    return Icons.group_outlined;
  }
  if (action.startsWith('vault.')) return Icons.lock_outline_rounded;
  if (action.startsWith('account.')) return Icons.person_outline_rounded;
  return Icons.history_rounded;
}

class _AuditEventCard extends StatelessWidget {
  const _AuditEventCard({required this.app, required this.event});

  final AppController app;
  final AuditEvent event;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final (resultLabel, resultTone) = switch (event.result) {
      'success' => (l10n.succeeded, palette.teal),
      'failure' => (l10n.failed, palette.red),
      _ => (l10n.unknownResult, palette.muted),
    };
    final tone = event.result == 'failure'
        ? palette.red
        : event.source == 'maintenance'
        ? palette.orange
        : palette.teal;
    final at = event.occurredAt.toLocal();
    final time = Tooltip(
      message: DateFormat.yMMMd(l10n.localeName).add_jms().format(at),
      child: Text(
        DateFormat.jm(l10n.localeName).format(at),
        style: TextStyle(
          fontSize: 12,
          color: palette.muted,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    final badge = Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: .12),
        // Concentric with the timeline block, 16px in.
        borderRadius: BorderRadius.circular(
          concentricRadius(
            workspaceBlockRadius(context),
            16,
            floor: AppDensity.of(context).radiusSm,
          ),
        ),
      ),
      child: Icon(_auditActionIcon(event), size: 17, color: tone),
    );
    String? deviceName(String? id) => switch (app.auditDeviceRows[id]) {
      final row? => deviceActivityDisplayName(l10n, row),
      null => null,
    };
    // Whom or what it happened to, when that is someone else.
    final subject = switch (event.resourceType) {
      'membership' || 'account' when event.resourceId != event.actorUserId =>
        app.auditUserNames[event.resourceId],
      'device' when event.resourceId != event.actorDeviceId => deviceName(
        event.resourceId,
      ),
      _ => null,
    };
    final who = [
      if (event.source == 'maintenance') l10n.maintenanceJobs,
      if (event.actorUserId case final id?)
        app.auditUserNames[id] ??
            (id == app.currentAccountId ? null : l10n.auditOtherAccount),
      deviceName(event.actorDeviceId),
    ].nonNulls.join(' · ');
    final title = Text(
      [_auditActionLabel(event.action), ?subject].join(' · '),
      style: TextStyle(
        fontSize: 13.5,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
    );
    final chip = WrapStatusChip(label: resultLabel, tone: resultTone);
    final meta = who.isEmpty
        ? null
        : Text(
            who,
            style: TextStyle(
              color: palette.muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth >= 560) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 60,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: time,
                  ),
                ),
                badge,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: title),
                          const SizedBox(width: 10),
                          chip,
                        ],
                      ),
                      if (meta != null) ...[const SizedBox(height: 3), meta],
                    ],
                  ),
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              badge,
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [chip, time],
                    ),
                    if (meta != null) ...[const SizedBox(height: 5), meta],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The slim page bar at the foot of the timeline.
class _AuditPager extends StatelessWidget {
  const _AuditPager({required this.app, required this.count});

  final AppController app;
  final int count;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final l10n = context.l10n;
    final onPrevious = app.auditLoading || !app.auditHasPrevious
        ? null
        : app.previousAuditPage;
    final onNext = app.auditLoading || !app.auditHasMore
        ? null
        : app.nextAuditPage;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: LayoutBuilder(
        builder: (context, box) {
          // Narrow windows keep both buttons as icons; their names stay in
          // the tooltips and the semantics.
          final iconsOnly = box.maxWidth < 430;
          const compact = ButtonStyle(visualDensity: VisualDensity.compact);
          return Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      l10n.pageValuevalue2(app.auditPageIndex + 1),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                    if (count > 0)
                      Text(
                        l10n.auditEventCount(count),
                        style: TextStyle(fontSize: 12, color: palette.muted),
                      ),
                  ],
                ),
              ),
              if (iconsOnly) ...[
                IconButton(
                  tooltip: l10n.previousPage,
                  onPressed: onPrevious,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(
                  tooltip: l10n.nextPage,
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ] else ...[
                TextButton.icon(
                  style: compact,
                  onPressed: onPrevious,
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: Text(l10n.previousPage),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  style: compact,
                  iconAlignment: IconAlignment.end,
                  onPressed: onNext,
                  icon: const Icon(Icons.chevron_right_rounded, size: 18),
                  label: Text(l10n.nextPage),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _AuditErrorPanel extends StatelessWidget {
  const _AuditErrorPanel({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.tinted(palette.red, base: workspaceBlockFill(context)),
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: palette.red, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    liveRegion: true,
                    container: true,
                    label: context.l10n.couldntLoadAuditRecords,
                    excludeSemantics: true,
                    child: Text(
                      context.l10n.couldntLoadAuditRecords,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: palette.text,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    app.auditError!,
                    style: TextStyle(
                      color: palette.muted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: app.auditLoading ? null : app.refreshAudit,
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: Text(context.l10n.retryFromTheFirstPage),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AuditInlineNotice extends StatelessWidget {
  const _AuditInlineNotice({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) =>
      PageNotice(icon: icon, tone: color, message: text);
}

String _auditActionLabel(String action) => switch (action) {
  'account.created' => currentL10n.accountCreated,
  'account.deletion_requested' => currentL10n.accountDeletionScheduled,
  'account.deletion_scheduled' => currentL10n.accountDeletionScheduled,
  'account.deletion_cancelled' => currentL10n.accountDeletionCancelled,
  'account.deletion_canceled' => currentL10n.accountDeletionCancelled,
  'account.purged' => currentL10n.accountDataCleared,
  'auth.account_recovered' => currentL10n.accountRecoveryCompleted,
  'auth.account_recovery_disabled' => currentL10n.accountRecoveryDisabled,
  'auth.account_recovery_enabled' => currentL10n.accountRecoveryEnabled,
  'auth.account_recovery_key_envelopes_updated' =>
    currentL10n.recoveryKeyDeviceEnvelopesUpdated,
  'auth.account_recovery_rotated' => currentL10n.accountRecoveryKeyRotated,
  'auth.mfa_login_challenge_created' => currentL10n.multiFactorSignInStarted,
  'auth.mfa_recovery_codes_rotated' =>
    currentL10n.multiFactorRecoveryCodesRotated,
  'auth.mfa_reset_by_recovery' =>
    currentL10n.multiFactorAuthenticationWasResetAfter2,
  'auth.mfa_state_reset_by_restore' =>
    currentL10n.multiFactorAuthenticationWasResetAfter,
  'auth.mfa_totp_disabled' => currentL10n.multiFactorAuthenticationTurnedOff,
  'auth.mfa_totp_enabled' => currentL10n.multiFactorAuthenticationEnabled,
  'auth.login_succeeded' => currentL10n.signedIn,
  'auth.login_failed' => currentL10n.signInFailed,
  'auth.logout_succeeded' => currentL10n.signedOut,
  'auth.password_set_by_admin' => currentL10n.passwordSetByAdmin,
  'auth.password_changed' ||
  'auth.password_reset' => currentL10n.masterPasswordChanged,
  'auth.password_change_failed' => currentL10n.couldntChangeTheMasterPassword,
  'auth.refresh_reuse_detected' =>
    currentL10n.refreshCredentialReplayDetectedTheRelated,
  'device.registered' => currentL10n.deviceApproved2,
  'device.revoked' => currentL10n.deviceRevoked,
  'device.sessions_signed_out' => currentL10n.deviceSignedOut,
  'relay.ticket_issued' => currentL10n.sshRelayConnectionTicketIssued,
  'relay.connected' => currentL10n.sshRelayConnected,
  'remote_access.advert_updated' => currentL10n.remoteDevicesAuditAdvertUpdated,
  'remote_access.link_opened' => currentL10n.remoteDevicesAuditLinkOpened,
  'remote_access.link_closed' => currentL10n.remoteDevicesAuditLinkClosed,
  'remote_access.link_declined' => currentL10n.remoteDevicesAuditLinkDeclined,
  'remote_access.server_desktop_opened' =>
    currentL10n.remoteDevicesAuditServerDesktopOpened,
  'vault.created' => currentL10n.vaultCreated,
  'vault.invitation_created' => currentL10n.memberInvitationCreated,
  'vault.invitation.created' => currentL10n.memberInvitationCreated,
  'vault.invitation_accepted' => currentL10n.memberInvitationAccepted,
  'vault.invitation.accepted' => currentL10n.memberInvitationAccepted,
  'vault.key_rotated' => currentL10n.vaultKeyRotated,
  'vault.key.rotated' => currentL10n.vaultKeyRotated,
  'vault.sync_batch_committed' => currentL10n.vaultEncryptedDataSynced,
  'vault.member_role_changed' => currentL10n.memberPermissionsChanged,
  'vault.member_revoked' => currentL10n.memberAccessRevoked,
  'vault.conflict_resolved' => currentL10n.vaultConflictResolved,
  'vault.ownership_transferred' => currentL10n.vaultOwnershipTransferred,
  'vault.deletion_requested' => currentL10n.vaultDeletionScheduled,
  'vault.deletion_scheduled' => currentL10n.vaultDeletionScheduled,
  'vault.deletion_cancelled' => currentL10n.vaultDeletionCancelled,
  'vault.deletion_canceled' => currentL10n.vaultDeletionCancelled,
  'vault.purged' => currentL10n.vaultPurged,
  _ => action.replaceAll('.', ' · '),
};
