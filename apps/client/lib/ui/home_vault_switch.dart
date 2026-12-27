import 'package:flutter/material.dart';

import 'dart:async';

import '../api/api_client.dart';
import '../cloud/cloud_access_service.dart';
import 'cloud_access/organizations_page.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_menu.dart';
import 'app_theme.dart';
import 'home_toolbar.dart';
import 'settings_controls.dart';
import 'cloud_access/team_vaults.dart';
import 'credential_visibility/credential_visibility_widgets.dart';

/// One team Vault can be granted to several teams. Its ID is the stable
/// source of a Host, including when its display name or grants change.
/// Resolve collisions over the full list, never the filtered search results.
Map<String, Color> homeTeamColors(Iterable<String> vaultIds) {
  const colors = [
    Color(0xff2364bf),
    Color(0xff9b4050),
    Color(0xff9a3fa7),
    Color(0xffb14b12),
    Color(0xff5948bd),
    Color(0xffad325c),
    Color(0xff126e8c),
    Color(0xff885e04),
    Color(0xff895431),
    Color(0xff6d488d),
    Color(0xffa83431),
    Color(0xff465984),
  ];
  final result = <String, Color>{};
  final used = <Color>{};
  for (final id in vaultIds.toSet().toList()..sort()) {
    var hash = 0;
    for (final unit in id.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    var index = hash % colors.length;
    if (used.length < colors.length) {
      while (used.contains(colors[index])) {
        index = (index + 1) % colors.length;
      }
      result[id] = colors[index];
    } else {
      // A golden-angle step separates nearby IDs even past the palette.
      // The hue arc wraps from blue through violet and red to gold.
      Color badge(double angle) => HSLColor.fromAHSL(
        1,
        (195 + angle * 220 / 360) % 360,
        .58,
        .35,
      ).toColor();
      var angle = (hash % 360).toDouble();
      var color = badge(angle);
      for (var i = 0; i < 360 && used.contains(color); i++) {
        angle = (angle + 137.508) % 360;
        color = badge(angle);
      }
      result[id] = color;
    }
    used.add(result[id]!);
  }
  return result;
}

Map<String, Color> homeVaultColors(AppController app) => homeTeamColors(
  app.vaults.where((v) => app.vaultOrganization(v.id) != null).map((v) => v.id),
);

String vaultFilterLabel(AppLocalizations l10n, VaultScopeFilter value) =>
    switch (value) {
      VaultScopeFilter.all => l10n.all,
      VaultScopeFilter.personal => l10n.vaultScopePersonal,
      VaultScopeFilter.team => l10n.cloudAccessInitialTeam,
    };

class VaultScopeSwitch extends StatelessWidget {
  const VaultScopeSwitch({
    required this.prefix,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String prefix;
  final VaultScopeFilter? value;
  final ValueChanged<VaultScopeFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.copyWith(
          labelLarge: theme.textTheme.labelLarge?.copyWith(
            fontSize: homeToolbarFontSize,
          ),
        ),
      ),
      child: SettingsSegments<VaultScopeFilter>(
        value: value,
        options: [
          for (final filter in VaultScopeFilter.values)
            (
              value: filter,
              label: vaultFilterLabel(context.l10n, filter),
              key: ValueKey('${prefix}_scope_${filter.name}'),
              icon: switch (filter) {
                VaultScopeFilter.all => Icons.layers_outlined,
                VaultScopeFilter.personal => Icons.person_outline_rounded,
                VaultScopeFilter.team => Icons.groups_rounded,
              },
            ),
        ],
        onChanged: onChanged,
      ),
    );
  }
}

/// Keep a single target for scope and Vault selection when the three
/// segments would crowd out the organization and member actions.
class HomeVaultControls extends StatelessWidget {
  const HomeVaultControls({
    required this.app,
    required this.onSelect,
    required this.sharing,
    super.key,
  });

  final AppController app;
  final ValueChanged<String?> onSelect;
  final Widget sharing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      const target = kMinInteractiveDimension;
      final gap = width < 360 ? 4.0 : 8.0;
      final hasPicker = app.canMixHomeVaults;
      // Reserve space for the organization, members and refresh targets
      // before deciding whether to expose all three scope tabs.
      final reserved = 3 * target + gap * 2;
      final compact =
          width < HomeVaultSwitch.expandedWidth + reserved || scale > 1.4;
      final pickerWidth = !hasPicker
          ? 0.0
          : compact
          ? (width - reserved).clamp(target, app.allHomeVaults ? 100.0 : 132.0)
          : app.hasHomeTeams
          ? HomeVaultSwitch.expandedWidth
          : 200.0;
      final orgWidth = (width - pickerWidth - 140 - gap * 2).clamp(
        target,
        235.0,
      );
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: gap,
        children: [
          if (hasPicker)
            ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: compact ? pickerWidth : 0,
                maxWidth: pickerWidth,
              ),
              child: HomeVaultSwitch(
                app: app,
                onSelect: onSelect,
                compact: compact,
              ),
            ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: orgWidth),
            child: HomeOrganizations(
              key: ValueKey((app.authScopeToken, app.currentAccountId)),
              app: app,
              compact: orgWidth < 120 * scale,
            ),
          ),
          Flexible(child: sharing),
        ],
      );
    },
  );
}

/// Make the whole count a target for the member directory. Keep Refresh
/// separate even when there is only room for two icon buttons.
class HomeCatalogActions extends StatelessWidget {
  const HomeCatalogActions({
    required this.count,
    required this.onMembers,
    required this.onRefresh,
    super.key,
  });

  final int count;
  final VoidCallback onMembers;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final label = context.l10n.countHosts(count);
      final width = constraints.maxWidth;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: Tooltip(
              message: '${context.l10n.cloudAccessTabMembers} · $label',
              child: Semantics(
                button: true,
                child: InkWell(
                  key: const ValueKey('home_members'),
                  onTap: onMembers,
                  borderRadius: BorderRadius.circular(
                    AppDensity.of(context).radiusMd,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 48),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.people_alt_outlined, size: 20),
                        if (width >= 74 + 72 * scale) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              label,
                              style: TextStyle(
                                color: context.palette.muted,
                                fontSize: homeToolbarFontSize,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            child: IconButton(
              key: const ValueKey('home_refresh'),
              tooltip: context.l10n.refresh,
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ),
        ],
      );
    },
  );
}

/// The shortcut by Home's sort menu and the workspace menu share one choice.
class HomeVaultSwitch extends StatelessWidget {
  const HomeVaultSwitch({
    required this.app,
    required this.onSelect,
    this.compact = false,
    super.key,
  });

  static const expandedWidth = 330.0;
  final bool compact;
  final AppController app;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final mixed = app.allHomeVaults;
    final all = mixed && app.homeFilter == VaultScopeFilter.all;
    final grouped = app.hasHomeTeams;
    final current = app.currentVaultId;
    String label(VaultDescriptor vault) => credentialVisibilityVaultMenuLabel(
      context.l10n,
      vault,
      teamVaultDisplayName(app, vault.id),
    );
    final style = context.palette;
    final colors = homeVaultColors(app);
    Widget icon(String id) => colors[id] == null
        ? Icon(teamVaultIcon(app, id), size: 20)
        : _TeamMark(color: colors[id]!, size: 22);
    final currentLabel = mixed
        ? vaultFilterLabel(context.l10n, app.homeFilter)
        : label(app.activeVault!);
    final radius = BorderRadius.circular(AppDensity.of(context).radiusMd);
    final picker = PopupMenuButton<Object>(
      borderRadius: radius,
      key: const ValueKey('home_vault_switch'),
      tooltip: mixed ? '${context.l10n.vaults} · $currentLabel' : currentLabel,
      position: PopupMenuPosition.under,
      onSelected: (value) => switch (value) {
        VaultScopeFilter.all => onSelect(null),
        final VaultScopeFilter scope => app.filterHomeVaults(scope),
        final String id => onSelect(id),
        _ => throw StateError('Unknown Vault selection'),
      },
      itemBuilder: (context) => [
        appCheckedMenuItem(
          context,
          key: const ValueKey('home_vault_all'),
          value: VaultScopeFilter.all,
          checked: all,
          child: Text(context.l10n.all),
        ),
        if (compact && grouped)
          for (final scope in [
            VaultScopeFilter.personal,
            VaultScopeFilter.team,
          ])
            appCheckedMenuItem<Object>(
              context,
              key: ValueKey('home_scope_${scope.name}'),
              value: scope,
              checked: mixed && app.homeFilter == scope,
              child: Text(vaultFilterLabel(context.l10n, scope)),
            ),
        const PopupMenuDivider(),
        for (final vault in app.vaults)
          appCheckedMenuItem(
            context,
            key: ValueKey('home_vault_${vault.id}'),
            value: vault.id,
            checked: !mixed && vault.id == current,
            child: Row(
              children: [
                icon(vault.id),
                const SizedBox(width: 8),
                Flexible(child: Text(label(vault))),
              ],
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48),
        child: compact
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: style.accentContainer,
                  borderRadius: radius,
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          mixed ? currentLabel : app.currentVaultName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: style.onAccentContainer,
                            fontSize: homeToolbarFontSize,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: style.onAccentContainer,
                      ),
                    ],
                  ),
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (mixed && grouped)
                    const Icon(Icons.folder_open_outlined, size: 20)
                  else if (all)
                    Text(
                      context.l10n.all,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: homeToolbarFontSize,
                        color: style.accentText,
                      ),
                    )
                  else ...[
                    icon(current),
                    if (!grouped &&
                        MediaQuery.sizeOf(context).width >= 760) ...[
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 140),
                        child: Text(
                          app.vaultOrganization(current)?.name ??
                              app.currentVaultName,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: homeToolbarFontSize,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                  Icon(Icons.expand_more_rounded, size: 16, color: style.muted),
                ],
              ),
      ),
    );
    if (compact || !grouped) return picker;
    return SizedBox(
      width: expandedWidth,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: VaultScopeSwitch(
              prefix: 'home',
              value: mixed ? app.homeFilter : null,
              onChanged: app.filterHomeVaults,
            ),
          ),
          picker,
        ],
      ),
    );
  }
}

/// The top corner is free even when the device and cloud badges both show.
class HomeVaultBadge extends StatelessWidget {
  const HomeVaultBadge({
    required this.teamColor,
    required this.label,
    required this.child,
    super.key,
  });

  final Color? teamColor;
  bool get team => teamColor != null;
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          top: -3,
          end: -3,
          child: Tooltip(
            message: label,
            child: _TeamMark(color: teamColor, size: 19),
          ),
        ),
      ],
    );
  }
}

class _TeamMark extends StatelessWidget {
  const _TeamMark({required this.color, required this.size});
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ?? p.surfaceRaised,
        border: Border.all(color: p.surface, width: 1.5),
      ),
      child: Icon(
        color == null ? Icons.person_rounded : Icons.groups_rounded,
        color: color == null ? p.text : Colors.white,
        size: size - 5,
      ),
    );
  }
}

/// Membership in an organization is independent of grants to any one Vault.
class HomeOrganizations extends StatefulWidget {
  const HomeOrganizations({required this.app, this.compact = false, super.key});
  final bool compact;
  final AppController app;
  @override
  State<HomeOrganizations> createState() => _HomeOrganizationsState();
}

class _HomeOrganizationsState extends State<HomeOrganizations> {
  List<({String id, String name, int count})>? _orgs;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final app = widget.app;
    final scope = app.authScopeToken;
    if (!app.authenticated || !CloudAccessService(app).organizationsAvailable) {
      return;
    }
    try {
      final response = await CloudAccessService(app).api.orgs();
      final orgs = [
        for (final row in (response['organizations'] as List).cast<Map>())
          (
            id: row['org_id'] as String,
            name: row['name'] as String,
            count: row['member_count'] as int,
          ),
      ];
      if (mounted && scope == app.authScopeToken && !app.workspaceLocked) {
        setState(() => _orgs = orgs);
      }
    } on Object {
      // A locally opened team vault still supplies its organization's name.
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final names = {
      if (_orgs != null)
        for (final org in _orgs!) org.id: org.name
      else
        for (final vault in app.vaults)
          if (app.vaultOrganization(vault.id) case final org?) org.id: org.name,
    };
    if (names.isEmpty) return const SizedBox.shrink();
    final one = names.length == 1;
    final count = one ? _orgs?.firstOrNull?.count : names.length;
    final palette = context.palette;
    final l10n = context.l10n;
    final radius = BorderRadius.circular(AppDensity.of(context).radiusMd);
    final label = one ? names.values.single : l10n.cloudAccessOrganizations;
    return Tooltip(
      message: widget.compact
          ? '$label · ${l10n.cloudAccessOrganizationsSubtitle}'
          : l10n.cloudAccessOrganizationsSubtitle,
      child: Material(
        color: palette.accentContainer,
        borderRadius: radius,
        child: InkWell(
          key: const ValueKey('home_organizations'),
          borderRadius: radius,
          onTap: () async {
            final service = CloudAccessService(app);
            await showOrganizationsDialog(
              context,
              service: service,
              orgId: one ? names.keys.single : null,
            );
            if (mounted) unawaited(_load());
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, maxWidth: 235),
            child: widget.compact
                ? Icon(
                    Icons.apartment_rounded,
                    size: 21,
                    color: palette.onAccentContainer,
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.groups_rounded,
                          size: 20,
                          color: palette.onAccentContainer,
                        ),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.onAccentContainer,
                              fontWeight: FontWeight.w600,
                              fontSize: homeToolbarFontSize,
                            ),
                          ),
                        ),
                        if (count != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            count.toString(),
                            style: TextStyle(
                              color: palette.onAccentContainer,
                              fontWeight: FontWeight.w600,
                              fontSize: homeToolbarFontSize,
                            ),
                          ),
                        ],
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 17,
                          color: palette.onAccentContainer,
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
