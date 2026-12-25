import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import 'app_theme.dart';
import 'cloud_access/team_vaults.dart';
import 'credential_visibility/credential_visibility_widgets.dart';

/// One team Vault can be granted to several teams. Its ID is the stable
/// source of a Host, including when its display name or grants change.
/// Resolve collisions over the full list, never the filtered search results.
Map<String, Color> homeTeamColors(Iterable<String> vaultIds) {
  const colors = [
    Color(0xff2364bf),
    Color(0xff087968),
    Color(0xff9a3fa7),
    Color(0xffb14b12),
    Color(0xff5948bd),
    Color(0xffad325c),
    Color(0xff126e8c),
    Color(0xff61721b),
    Color(0xff895431),
    Color(0xff397448),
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
      var angle = (hash % 360).toDouble();
      var color = HSLColor.fromAHSL(1, angle, .58, .35).toColor();
      for (var i = 0; i < 360 && used.contains(color); i++) {
        angle = (angle + 137.508) % 360;
        color = HSLColor.fromAHSL(1, angle, .58, .35).toColor();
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

/// The shortcut by Home's sort menu and the workspace menu share one choice.
class HomeVaultSwitch extends StatelessWidget {
  const HomeVaultSwitch({required this.app, required this.onSelect, super.key});

  final AppController app;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final all = app.allHomeVaults;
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
    return PopupMenuButton<String>(
      key: const ValueKey('home_vault_switch'),
      tooltip: all ? 'All' : label(app.activeVault!),
      position: PopupMenuPosition.under,
      onSelected: (value) => onSelect(value == 'all' ? null : value),
      itemBuilder: (context) => [
        CheckedPopupMenuItem(
          key: const ValueKey('home_vault_all'),
          value: 'all',
          checked: all,
          child: const Text('All'),
        ),
        const PopupMenuDivider(),
        for (final vault in app.vaults)
          CheckedPopupMenuItem(
            key: ValueKey('home_vault_${vault.id}'),
            value: vault.id,
            checked: !all && vault.id == current,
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
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (all)
              Text(
                'All',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: style.accentText,
                ),
              )
            else
              icon(current),
            Icon(Icons.expand_more_rounded, size: 16, color: style.muted),
          ],
        ),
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
