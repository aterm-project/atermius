import 'package:flutter/material.dart';

import '../cloud/cloud_access_service.dart' show CloudAccessService;
import '../credential_visibility/credential_visibility_service.dart';
import '../domain/instance_access.dart';
import '../domain/quick_connect.dart';
import 'admin_accounts.dart';
import 'admin_audit.dart';
import 'admin_backup.dart';
import 'admin_organizations.dart';
import 'admin_overview.dart';
import 'admin_panel.dart';
import 'admin_roles.dart';
import 'admin_security_panel.dart';
import 'admin_vaults.dart';
import 'admin_workspace_agents.dart';
import 'credential_visibility/credential_visibility_admin_ui.dart';
import 'online_center.dart';
import 'settings_scaffold.dart';

export 'admin_overview.dart' show adminHomeSection;

/// Section registry of the admin console ([AdminPanel]).
///
/// Every instance-wide function is one entry here, shown in this order. To add
/// another global function later (for example an online sandbox), append an
/// [AdminPanelSection] with its own id, labels and builder; use `available`
/// when the instance may not offer it.
List<AdminPanelSection> adminPanelSections(
  ValueChanged<QuickConnectRequest> onQuickConnect,
) => [
  adminOverviewSection(),
  AdminPanelSection(
    id: 'online',
    icon: Icons.public_outlined,
    title: (l10n) => l10n.onlineCenter,
    wide: true,
    available: (app) =>
        onlineCenterAvailable(app) &&
        app.canInstance(InstanceCapability.accountsRead),
    builder: (_, app) => OnlineCenter.forAccount(app, admin: true),
  ),
  adminAccountsSection(),
  AdminPanelSection(
    id: 'roles',
    icon: Icons.badge_outlined,
    title: (l10n) => l10n.adminRoleSection,
    wide: true,
    available: (app) =>
        app.instanceRolesAvailable &&
        app.canInstance(InstanceCapability.overviewRead),
    builder: (_, app) => AdminRolesSection(
      key: ValueKey((app, app.api, app.authScopeToken)),
      app: app,
    ),
  ),
  AdminPanelSection(
    id: 'organizations',
    icon: Icons.apartment_outlined,
    title: (l10n) => l10n.adminOrgTitle,
    wide: true,
    available: (app) =>
        CloudAccessService(app).organizationsV2Available &&
        app.canInstance(InstanceCapability.organizationsRead),
    builder: (_, app) => AdminOrganizationsSection(
      key: ValueKey((app, app.api, app.authScopeToken)),
      app: app,
    ),
  ),
  AdminPanelSection(
    id: 'access',
    icon: Icons.admin_panel_settings_outlined,
    title: (l10n) => l10n.adminPanelAccessTitle,
    // Credential visibility is all the section holds; without it there is
    // nothing to show.
    available: (app) =>
        app.isInstanceAdmin && credentialVisibilitySupported(app),
    builder: (_, app) => SettingsCards(
      children: [
        // credential-visibility: default mode, escrow key, viewer.
        CredentialVisibilityAdminCard(app: app),
      ],
    ),
  ),
  AdminPanelSection(
    id: 'security',
    icon: Icons.shield_outlined,
    title: (l10n) => l10n.instanceSecurityTitle,
    available: (app) => app.isInstanceAdmin,
    builder: (_, app) => InstanceAdminSecurityPanel(
      key: ValueKey((app, app.authScopeToken)),
      app: app,
    ),
  ),
  AdminPanelSection(
    id: 'workspace-agents',
    icon: Icons.hub_outlined,
    title: (l10n) => l10n.waTitle,
    available: (app) =>
        app.isInstanceAdmin &&
        (app.instance?.capabilities.contains('workspace_agent_admin_v1') ??
            false),
    builder: (_, app) => WorkspaceAgentsAdmin(
      key: ValueKey((
        app,
        app.api,
        app.session?.accountId,
        app.session?.deviceId,
        app.instance?.instanceId,
        app.instance?.generation,
      )),
      app: app,
      onConnect: onQuickConnect,
    ),
  ),
  adminVaultsSection(),
  adminBackupSection(),
  adminAuditSection(),
];
