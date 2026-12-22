import 'package:flutter/material.dart';

import '../../api/api_client.dart';
import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../surfaces.dart';
import '../app_motion.dart';

/// Maps stable error codes (never translated strings) to localized text.
String cloudAccessErrorText(BuildContext context, Object error) {
  final l10n = context.l10n;
  final code = switch (error) {
    CloudAccessException(:final code) => code,
    OperationScopeEndedException(:final serverCommitted) =>
      serverCommitted ? 'scope_ended_committed' : 'scope_changed',
    ApiException(:final code) => code,
    _ => '',
  };
  return switch (code) {
    'links_unavailable' ||
    'GATEWAY_DISABLED' => l10n.cloudAccessErrorLinksUnavailable,
    'protocol_unavailable' ||
    'HOST_SHARE_UNSUPPORTED' => l10n.cloudAccessErrorProtocolUnavailable,
    'owner_required' ||
    'VAULT_ROLE_REQUIRED' => l10n.cloudAccessErrorOwnerRequired,
    'jump_host' => l10n.cloudAccessErrorJumpHost,
    'port_forward' => l10n.cloudAccessErrorPortForward,
    'host_key_required' ||
    'HOST_KEY_REQUIRED' => l10n.cloudAccessErrorHostKeyRequired,
    'certificate_required' => l10n.cloudAccessErrorCertificateRequired,
    'login_required' => l10n.cloudAccessErrorLoginRequired,
    'host_not_synced' ||
    'HOST_REVISION_CHANGED' ||
    'CAPSULE_STALE' => l10n.cloudAccessErrorHostChanged,
    'share_plan_blocked' => l10n.cloudAccessErrorPlanBlocked,
    'scope_changed' ||
    'selection_superseded' ||
    'signed_out' ||
    'no_vault' => l10n.cloudAccessErrorScopeChanged,
    'scope_ended_committed' => l10n.cloudAccessErrorScopeEndedCommitted,
    'sharing_vault_not_synced' => l10n.cloudAccessErrorNotSynced,
    'TARGET_DENIED' => l10n.cloudAccessErrorTargetDenied,
    'SLUG_TAKEN' => l10n.cloudAccessErrorSlugTaken,
    'SLUG_INVALID' => l10n.cloudAccessErrorSlugInvalid,
    'SHARE_LINK_LIMIT' => l10n.cloudAccessErrorTooManyLinks,
    'SHARE_LINK_INVALID' => l10n.cloudAccessErrorInvalidOptions,
    'ORG_ROLE_REQUIRED' => l10n.cloudAccessErrorOrgRoleRequired,
    'ORG_HAS_VAULTS' => l10n.orgManageErrorHasVaults,
    'ORG_REVISION_CONFLICT' => l10n.orgManageErrorOrgConflict,
    'TEAM_REVISION_CONFLICT' => l10n.orgManageErrorTeamConflict,
    'ORG_NAME_TAKEN' => l10n.orgManageErrorOrgNameTaken,
    'TEAM_NAME_TAKEN' => l10n.orgManageErrorTeamNameTaken,
    'GRANTS_REVISION_CONFLICT' => l10n.orgManageErrorGrantsConflict,
    'ORG_MEMBER_REQUIRED' => l10n.orgManageErrorMemberRequired,
    'ORG_CREATION_RESTRICTED' => l10n.cloudAccessErrorOrgCreationRestricted,
    'ORG_LAST_OWNER' => l10n.cloudAccessErrorLastOwner,
    'ORG_INVITATION_UNAVAILABLE' => l10n.cloudAccessErrorInvitationUnavailable,
    'ACCOUNT_NOT_FOUND' => l10n.cloudAccessErrorAccountNotFound,
    'SHARE_LINK_UNAVAILABLE' => l10n.cloudAccessGuestUnavailable,
    'SHARE_LINK_NOT_YET_VALID' => l10n.cloudAccessGuestNotYetValid,
    'SHARE_LINK_EXPIRED' => l10n.cloudAccessGuestExpired,
    'SHARE_LINK_EXHAUSTED' => l10n.cloudAccessGuestExhausted,
    'SHARE_LINK_SUSPENDED' ||
    'SHARE_ACCESS_REVOKED' => l10n.cloudAccessGuestSuspended,
    'GUEST_SESSION_REQUIRED' ||
    'GUEST_SESSION_ENDED' => l10n.cloudAccessGuestSessionEnded,
    'SHARE_CONCURRENCY_LIMIT' => l10n.cloudAccessGuestBusy,
    'RATE_LIMITED' => l10n.cloudAccessErrorRateLimited,
    _ => l10n.cloudAccessErrorGeneric,
  };
}

/// Content of a cloud-access [Dialog] opened with [showDialog]: the dialog
/// is the first block level, so cards in it take the next fill (as in
/// `showAppDialog`) and stay visible without an outline.
class CloudDialogSurface extends StatelessWidget {
  const CloudDialogSurface({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = context.palette;
    return SurfaceScope(
      depth: 1,
      innerRadius: AppDensity.of(context).radiusMd,
      child: Theme(
        data: theme.copyWith(
          cardTheme: theme.cardTheme.copyWith(color: palette.blockFill(2)),
        ),
        child: child,
      ),
    );
  }
}

/// Plain statement of the trusted-gateway model, shown wherever an owner
/// creates gateway access.
class CloudAccessTrustNotice extends StatelessWidget {
  const CloudAccessTrustNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final density = AppDensity.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.warningContainer,
        borderRadius: BorderRadius.circular(
          SurfaceScope.concentric(
            context,
            fallback: density.radiusMd,
            floor: density.radiusMd,
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.shield_outlined, size: 18, color: palette.orange),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              context.l10n.cloudAccessGatewayTrustNotice,
              style: TextStyle(
                color: palette.text,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class CloudAccessSection extends StatelessWidget {
  const CloudAccessSection({
    required this.title,
    required this.children,
    this.trailing,
    super.key,
  });
  final String title;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Wraps the action below the title when both do not fit (narrow
        // windows, longer translations) instead of overflowing.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            ?trailing,
          ],
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  );
}

/// A list row whose actions move below the text where there is no room for
/// both side by side.
class CloudRow extends StatelessWidget {
  const CloudRow({
    required this.title,
    this.icon,
    this.subtitle,
    this.actions = const [],
    super.key,
  });
  final Widget? icon;
  final Widget title;
  final Widget? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final below = actions.isNotEmpty && constraints.maxWidth < 430;
      final trailing = Wrap(
        spacing: 4,
        runSpacing: 4,
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: actions,
      );
      final tile = ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: icon,
        title: title,
        subtitle: subtitle,
        trailing: below || actions.isEmpty ? null : trailing,
      );
      if (!below) return tile;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tile,
          Align(alignment: AlignmentDirectional.centerEnd, child: trailing),
        ],
      );
    },
  );
}

Future<bool> confirmCloudAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool destructive = true,
}) async {
  final result = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.cloudAccessCancel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: context.palette.red)
              : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return result == true;
}

String cloudAccessShortTime(BuildContext context, String? iso) {
  if (iso == null) return '—';
  final value = DateTime.tryParse(iso)?.toLocal();
  if (value == null) return '—';
  final material = MaterialLocalizations.of(context);
  final time = material.formatTimeOfDay(TimeOfDay.fromDateTime(value));
  return '${material.formatShortDate(value)} $time';
}
