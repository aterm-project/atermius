import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../host_card_layout.dart';
import 'record_page.dart';

/// Keep siblings sorted, with each parent immediately before its subtree.
List<(LocalGroupRecord, int)> flattenLocalGroups(
  List<LocalGroupRecord> groups,
) {
  final children = <String?, List<LocalGroupRecord>>{};
  for (final group in groups) {
    children.putIfAbsent(group.parentId, () => []).add(group);
  }
  for (final siblings in children.values) {
    siblings.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
  }
  final result = <(LocalGroupRecord, int)>[];
  final visited = <String>{};
  void visit(String? parentId, int depth) {
    for (final group in children[parentId] ?? const <LocalGroupRecord>[]) {
      if (!visited.add(group.id)) continue;
      result.add((group, depth));
      visit(group.id, depth + 1);
    }
  }

  visit(null, 0);
  // Authenticated repository validation should make this unreachable. Keep
  // malformed legacy data visible rather than silently hiding records.
  for (final group in groups) {
    if (visited.add(group.id)) result.add((group, 0));
  }
  return result;
}

class LocalGroupList extends StatelessWidget {
  const LocalGroupList({
    super.key,
    required this.groups,
    required this.hosts,
    required this.onConnect,
    required this.menuBuilder,
  });

  final List<LocalGroupRecord> groups;
  final List<HostRecord> hosts;
  final ValueChanged<LocalGroupRecord>? onConnect;
  final Widget Function(LocalGroupRecord) menuBuilder;

  @override
  Widget build(BuildContext context) {
    final rows = flattenLocalGroups(groups);
    final names = {for (final group in groups) group.id: group.name};
    final childCounts = <String?, int>{};
    final hostCounts = <String?, int>{};
    for (final group in groups) {
      childCounts.update(
        group.parentId,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    for (final host in hosts) {
      hostCounts.update(host.groupId, (count) => count + 1, ifAbsent: () => 1);
    }
    String parentLabel(LocalGroupRecord group) {
      if (group.parentId == null) return context.l10n.topLevelGroup;
      final name = names[group.parentId];
      return name == null
          ? context.l10n.parentMissing
          : context.l10n.parentName(name);
    }

    return groups.isEmpty
        ? LocalEmptyState(
            icon: Icons.folder_outlined,
            title: context.l10n.noGroupsYet,
          )
        : ListView.separated(
            key: const ValueKey('local_group_list'),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            itemCount: rows.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final (group, depth) = rows[index];
              final narrow = MediaQuery.sizeOf(context).width < 360;

              final childrenCount = childCounts[group.id] ?? 0;
              final hostsCount = hostCounts[group.id] ?? 0;
              return Card(
                child: ListTile(
                  key: ValueKey('local_group_${group.id}'),
                  contentPadding: EdgeInsetsDirectional.only(
                    start: narrow ? 8 + depth * 12 : 16 + depth * 22,
                    end: narrow ? 4 : 12,
                  ),
                  horizontalTitleGap: narrow ? 8 : null,
                  leading: CircleAvatar(
                    radius: AppDensity.of(context).isCompact ? 16 : 18,
                    backgroundColor: group.color == 0
                        ? context.palette.surfaceRaised
                        : context.palette.groupSwatch(group.color),
                    child: Icon(
                      Icons.folder_outlined,
                      size: AppDensity.of(context).iconMd,
                    ),
                  ),
                  title: Text(group.name),
                  subtitle: Text(
                    context.l10n
                        .groupparentlabelHostscountHostsChildrencountSubgroups(
                          parentLabel(group),
                          hostsCount,
                          childrenCount,
                        ),
                  ),
                  onTap: onConnect == null || kIsWeb
                      ? null
                      : () => onConnect!(group),
                  trailing: menuBuilder(group),
                ),
              );
            },
          );
  }
}
