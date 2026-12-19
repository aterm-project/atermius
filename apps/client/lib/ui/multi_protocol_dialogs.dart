import 'package:flutter/material.dart';

import '../desktop/desktop_resolution.dart' show vncSettingsManifestKey;
import '../desktop/rdp_settings.dart' show rdpSettingsManifestKey;
import '../domain/host_merge.dart';
import '../domain/models.dart';
import '../domain/quick_connect.dart';
import '../l10n/l10n.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';

/// Multi-protocol Host helpers shared by the account workspace and local
/// profiles (docs/MULTI-PROTOCOL-HOSTS.md).

/// The saved Hosts that offer SSH, each as its SSH view: what Files, Group
/// layouts and other SSH-only features work with.
List<HostRecord> sshHostViews(Iterable<HostRecord> hosts) => [
  for (final host in hosts)
    if (host.supports(HostProtocol.ssh)) host.forProtocol(HostProtocol.ssh),
];

/// The saved Hosts a quick-connect [command] names, each as a view of the
/// protocol it asks for (a Host with several protocols matches by that
/// protocol's port and username).
List<HostRecord> quickConnectHostViews(
  QuickConnectRequest command,
  Iterable<HostRecord> hosts,
) => [
  for (final host in hosts)
    if (host.tryForProtocol(command.protocol) case final view?
        when command.matches(view))
      view,
];

/// The answer to [showSameAddressHostPrompt].
enum SameAddressChoice { addToExisting, separate, cancel }

/// Protocols joined for a sentence: "RDP, VNC" (Chinese and Japanese use
/// the ideographic comma).
String protocolListLabel(BuildContext context, Iterable<HostProtocol> list) {
  final code = Localizations.maybeLocaleOf(context)?.languageCode;
  final separator = code == 'zh' || code == 'ja' ? '、' : ', ';
  return list.map((p) => p.label).join(separator);
}

/// The protocols of [draft] that [target] does not offer yet, in [draft]'s
/// order (default first).
List<HostProtocol> newProtocolsFor(HostRecord target, HostRecord draft) => [
  for (final protocol in draft.canonical.protocols)
    if (!target.supports(protocol)) protocol,
];

/// Manifest entries that describe how one protocol connects; they travel
/// with that protocol when it moves into another Host.
const _protocolManifestKeys = <HostProtocol, List<String>>{
  HostProtocol.rdp: [rdpSettingsManifestKey],
  HostProtocol.vnc: [vncSettingsManifestKey],
  HostProtocol.ssh: ['ssh_legacy_algorithms'],
};

/// [target] (canonical, same id, same default) with every endpoint of
/// [draft] it does not offer yet, those protocols' display settings, and
/// [draft]'s tags. Protocols [target] already offers keep [target]'s login:
/// nothing that is saved is overwritten.
HostRecord hostWithProtocolsFrom(HostRecord target, HostRecord draft) {
  final source = draft.canonical;
  var merged = target.canonical;
  final added = newProtocolsFor(merged, source);
  if (added.isEmpty) return merged;
  for (final protocol in added) {
    merged = merged.withEndpoint(source.endpointFor(protocol)!);
  }
  final manifest = {...?merged.manifest};
  for (final protocol in added) {
    for (final key in _protocolManifestKeys[protocol] ?? const <String>[]) {
      final value = source.manifest?[key];
      if (value != null) manifest[key] = value;
    }
  }
  final tags = [...merged.tags];
  for (final tag in source.tags) {
    if (!tags.any((t) => t.toLowerCase() == tag.toLowerCase())) tags.add(tag);
  }
  return merged.copyWith(
    tags: tags,
    manifest: manifest.isEmpty ? null : manifest,
    clearManifest: manifest.isEmpty,
  );
}

/// Asks what to do with a new Host [draft] whose address matches the saved
/// Hosts in [existing] (ports ignored): add its protocol(s) to one of them,
/// save it as a separate Host, or go back. Hosts that already offer every
/// protocol of [draft] are not offered as a target. With nothing to offer
/// the answer is [SameAddressChoice.separate] without asking.
Future<({SameAddressChoice choice, HostRecord? target})>
showSameAddressHostPrompt(
  BuildContext context, {
  required HostRecord draft,
  required List<HostRecord> existing,
}) async {
  final candidates = [
    for (final host in existing)
      if (host.id != draft.id &&
          host.sameAddressAs(draft) &&
          newProtocolsFor(host, draft).isNotEmpty)
        host.canonical,
  ];
  if (candidates.isEmpty) {
    return (choice: SameAddressChoice.separate, target: null);
  }
  final result = await showAppDialog<_SameAddressResult>(
    context: context,
    builder: (_) => _SameAddressDialog(draft: draft, candidates: candidates),
  );
  if (result == null) return (choice: SameAddressChoice.cancel, target: null);
  return (choice: result.choice, target: result.target);
}

class _SameAddressResult {
  const _SameAddressResult(this.choice, [this.target]);
  final SameAddressChoice choice;
  final HostRecord? target;
}

class _SameAddressDialog extends StatelessWidget {
  const _SameAddressDialog({required this.draft, required this.candidates});

  final HostRecord draft;
  final List<HostRecord> candidates;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    return AlertDialog(
      key: const ValueKey('same-address-host-prompt'),
      title: Text(l10n.mpUiSameAddressTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final host in candidates)
                ListTile(
                  key: ValueKey('same-address-add-${host.id}'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: Icon(Icons.add_link, color: palette.accent),
                  title: Text(
                    l10n.mpUiAddProtocolsTo(
                      protocolListLabel(context, newProtocolsFor(host, draft)),
                      host.name,
                    ),
                  ),
                  subtitle: Text(
                    '${host.address} · '
                    '${protocolListLabel(context, host.protocols)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.pop(
                    context,
                    _SameAddressResult(SameAddressChoice.addToExisting, host),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('same-address-cancel'),
          onPressed: () => Navigator.pop(
            context,
            const _SameAddressResult(SameAddressChoice.cancel),
          ),
          child: Text(l10n.cancel),
        ),
        TextButton(
          key: const ValueKey('same-address-separate'),
          onPressed: () => Navigator.pop(
            context,
            const _SameAddressResult(SameAddressChoice.separate),
          ),
          child: Text(l10n.mpUiSaveSeparate),
        ),
      ],
    );
  }
}

/// Lets the user merge saved Hosts that share an address into one
/// multi-protocol Host. [hosts] are all saved Hosts; with [focusHostId] only
/// that Host's address is offered and it is the suggested target. Returns
/// the confirmed plan, or null when cancelled or when nothing can be merged
/// (then a short notice says so).
///
/// The caller saves `plan.merged`, saves
/// `repointJumpHosts(all, absorbedIds, plan.merged.id)`, then deletes
/// `plan.absorbed` (they go to the recycle bin).
Future<HostMergePlan?> showMergeHostsDialog(
  BuildContext context, {
  required List<HostRecord> hosts,
  String? focusHostId,
}) async {
  var groups = mergeableHostGroups(hosts);
  if (focusHostId != null) {
    groups = [
      for (final group in groups)
        if (group.hosts.any((h) => h.id == focusHostId)) group,
    ];
  }
  if (groups.isEmpty) {
    AppNotices.of(context).show(context.l10n.mpUiMergeNothing);
    return null;
  }
  return showAppDialog<HostMergePlan>(
    context: context,
    builder: (_) => _MergeHostsDialog(groups: groups, focusHostId: focusHostId),
  );
}

/// Same-address groups in [hosts] that hold at least two Hosts with
/// different protocols.
List<SameAddressHostGroup> mergeableHostGroups(Iterable<HostRecord> hosts) => [
  for (final group in sameAddressHostGroups(hosts))
    if (_bestTarget(group.hosts) != null) group,
];

/// Whether [host] shares its address with another Host it could merge with.
bool hostHasMergeableSameAddress(HostRecord host, Iterable<HostRecord> hosts) {
  final group = hostsAtAddress(hosts, host.address);
  if (group.length < 2) return false;
  return planHostMerge(
    host,
    group.where((h) => h.id != host.id),
  ).canMerge;
}

/// The target that absorbs the most Hosts of [group] (first wins a tie), or
/// null when no merge is possible.
HostRecord? _bestTarget(List<HostRecord> group) {
  HostRecord? best;
  var most = 0;
  for (final host in group) {
    final count = planHostMerge(
      host,
      group.where((h) => h.id != host.id),
    ).absorbed.length;
    if (count > most) {
      best = host;
      most = count;
    }
  }
  return best;
}

class _MergeHostsDialog extends StatefulWidget {
  const _MergeHostsDialog({required this.groups, this.focusHostId});

  final List<SameAddressHostGroup> groups;
  final String? focusHostId;

  @override
  State<_MergeHostsDialog> createState() => _MergeHostsDialogState();
}

class _MergeHostsDialogState extends State<_MergeHostsDialog> {
  late SameAddressHostGroup _group = widget.groups.first;
  late String _targetId = _initialTarget(_group);

  String _initialTarget(SameAddressHostGroup group) {
    final focus = widget.focusHostId;
    if (focus != null && group.hosts.any((h) => h.id == focus)) return focus;
    return (_bestTarget(group.hosts) ?? group.hosts.first).id;
  }

  HostMergePlan get _plan {
    final target = _group.hosts.firstWhere(
      (h) => h.id == _targetId,
      orElse: () => _group.hosts.first,
    );
    return planHostMerge(target, _group.hosts.where((h) => h.id != target.id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final theme = Theme.of(context);
    final plan = _plan;
    final muted = theme.textTheme.bodySmall?.copyWith(color: palette.muted);
    return AlertDialog(
      key: const ValueKey('merge-hosts-dialog'),
      title: Text(l10n.mpUiMergeTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, minWidth: 280),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.groups.length > 1) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final group in widget.groups)
                      ChoiceChip(
                        key: ValueKey('merge-group-${group.address}'),
                        label: Text('${group.address} (${group.hosts.length})'),
                        selected: identical(group, _group),
                        onSelected: (_) => setState(() {
                          _group = group;
                          _targetId = _initialTarget(group);
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              Text(l10n.mpUiMergeInto, style: muted),
              RadioGroup<String>(
                groupValue: _targetId,
                onChanged: (id) {
                  if (id != null) setState(() => _targetId = id);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final host in _group.hosts)
                      RadioListTile<String>(
                        key: ValueKey('merge-target-${host.id}'),
                        value: host.id,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          host.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            for (final endpoint in host.endpoints)
                              endpoint.username.isEmpty
                                  ? '${endpoint.protocol.label} '
                                        ':${endpoint.port}'
                                  : '${endpoint.protocol.label} '
                                        '${endpoint.username}:${endpoint.port}',
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              for (final host in plan.absorbed)
                _PlanLine(
                  icon: Icons.call_merge,
                  color: palette.accent,
                  text: l10n.mpUiMergeAdds(
                    protocolListLabel(context, host.protocols),
                    host.name,
                  ),
                ),
              for (final host in plan.skipped)
                _PlanLine(
                  icon: Icons.remove_circle_outline,
                  color: palette.muted,
                  text: l10n.mpUiMergeSkipped(host.name),
                ),
              if (plan.canMerge) ...[
                const SizedBox(height: 8),
                Text(l10n.mpUiMergeRecycleNote, style: muted),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('merge-hosts-cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('merge-hosts-confirm'),
          onPressed: plan.canMerge ? () => Navigator.pop(context, plan) : null,
          child: Text(l10n.mpUiMergeConfirm),
        ),
      ],
    );
  }
}

class _PlanLine extends StatelessWidget {
  const _PlanLine({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// Small protocol labels of a multi-protocol Host, the default first and
/// slightly stronger. Renders nothing for a single-protocol Host. With
/// [onOpen] each label opens the Host with its protocol.
class HostProtocolBadges extends StatelessWidget {
  const HostProtocolBadges({
    super.key,
    required this.host,
    this.dense = false,
    this.onOpen,
  });

  final HostRecord host;
  final bool dense;
  final void Function(HostProtocol)? onOpen;

  @override
  Widget build(BuildContext context) {
    if (!host.isMultiProtocol) return const SizedBox.shrink();
    final palette = context.palette;
    final protocols = host.protocols;
    final fontSize = dense ? 9.0 : 10.0;
    final l10n = context.l10n;
    return Wrap(
      spacing: dense ? 3 : 4,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (index, protocol) in protocols.indexed)
          _ProtocolBadge(
            key: ValueKey('host-protocol-badge-${host.id}-${protocol.name}'),
            label: protocol.label,
            fontSize: fontSize,
            primary: index == 0,
            palette: palette,
            tooltip: onOpen == null ? null : l10n.mpUiOpenWith(protocol.label),
            onTap: onOpen == null ? null : () => onOpen!(protocol),
          ),
      ],
    );
  }
}

class _ProtocolBadge extends StatelessWidget {
  const _ProtocolBadge({
    super.key,
    required this.label,
    required this.fontSize,
    required this.primary,
    required this.palette,
    this.tooltip,
    this.onTap,
  });

  final String label;
  final double fontSize;
  final bool primary;
  final AppPalette palette;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = primary ? palette.accentText : palette.muted;
    final fill = primary
        ? palette.accent.withValues(alpha: palette.isDark ? 0.18 : 0.12)
        : palette.muted.withValues(alpha: palette.isDark ? 0.16 : 0.10);
    final radius = BorderRadius.circular(4);
    Widget badge = DecoratedBox(
      decoration: BoxDecoration(color: fill, borderRadius: radius),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: fontSize * 0.45,
          vertical: 1,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: fontSize,
            height: 1.25,
            fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
            color: color,
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
    if (onTap != null) {
      badge = Material(
        type: MaterialType.transparency,
        child: InkWell(onTap: onTap, borderRadius: radius, child: badge),
      );
    }
    if (tooltip != null) badge = Tooltip(message: tooltip, child: badge);
    return badge;
  }
}
