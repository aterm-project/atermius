import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import 'ios_empty_state.dart';
import 'ios_icons.dart';
import 'ios_large_title_page.dart';
import 'ios_list.dart';
import 'ios_swipe_actions.dart';
import 'ios_tokens.dart';
import 'ios_workspace_scope.dart';

/// iPhone 纯血「片段」一级 Tab 页面。
///
/// 通过 [IosWorkspaceScope.of] 读取片段数据与新建/编辑/删除回调。
class IosSnippetsTab extends StatefulWidget {
  const IosSnippetsTab({super.key, this.library, this.footer});

  final IosSnippetLibrary? library;
  final String? footer;

  @override
  State<IosSnippetsTab> createState() => _IosSnippetsTabState();
}

class _IosSnippetsTabState extends State<IosSnippetsTab> {
  final TextEditingController _search = TextEditingController();
  String? _selectedTag;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(IosSnippetItem item) {
    if (_selectedTag != null && !item.tags.contains(_selectedTag)) {
      return false;
    }
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    return item.title.toLowerCase().contains(q) ||
        item.preview.toLowerCase().contains(q) ||
        item.tags.any((tag) => tag.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.library ?? IosWorkspaceScope.of(context);
    final l10n = context.l10n;

    final allTags = <String>{
      for (final item in scope.snippets) ...item.tags,
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    if (_selectedTag != null && !allTags.contains(_selectedTag)) {
      _selectedTag = null;
    }

    final filtered = scope.snippets.where(_matches).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

    final trailing = scope.addSnippet == null
        ? null
        : IosBarButton(
            key: const ValueKey('local_snippet_add'),
            icon: IosIcons.add,
            semanticLabel: l10n.addSnippet,
            onPressed: scope.busy ? null : scope.addSnippet,
          );

    final searchField = buildIosSearchTextField(
      context,
      key: const ValueKey('ios_snippets_search'),
      controller: _search,
      placeholder: l10n.snippets,
      onChanged: (_) => setState(() {}),
      onSuffixTap: () => setState(() {}),
    );

    final slivers = <Widget>[];

    // 可选标签胶囊筛选栏（存在标签时展示）
    if (allTags.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionMargin,
              ),
              children: [
                _TagFilterPill(
                  label: l10n.r7NavLogFilterAll,
                  selected: _selectedTag == null,
                  onTap: () => setState(() => _selectedTag = null),
                ),
                for (final tag in allTags)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 8),
                    child: _TagFilterPill(
                      label: tag,
                      selected: _selectedTag == tag,
                      onTap: () => setState(
                        () => _selectedTag = _selectedTag == tag ? null : tag,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 12)));
    }

    if (scope.snippets.isEmpty) {
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            icon: IosIcons.snippets,
            title: l10n.noSnippetsYet,
            message: l10n.addAScriptOrAStructured,
            actionLabel: scope.addSnippet != null ? l10n.addSnippet : null,
            onAction: scope.busy ? null : scope.addSnippet,
          ),
        ),
      );
    } else if (filtered.isEmpty) {
      slivers.add(
        SliverIosEmptyState(
          child: IosEmptyState(
            icon: IosIcons.search,
            title: l10n.r7NavLogNoMatches,
          ),
        ),
      );
    } else {
      slivers.add(
        SliverToBoxAdapter(
          child: IosListSection(
            key: const ValueKey('local_snippet_list'),
            footer: widget.library == null && scope.runSnippet == null
                ? l10n.localModeOnlyManagesEncryptedSnippets
                : widget.footer,
            separatorIndent: IosListSection.indentForIcon(),
            children: [
              for (final item in filtered)
                _IosSnippetRow(item: item, scope: scope),
            ],
          ),
        ),
      );
    }

    return IosLargeTitlePage(
      key: const ValueKey('ios_snippets_tab'),
      title: l10n.snippets,
      trailing: trailing,
      searchField: searchField,
      onRefresh: scope.refresh,
      slivers: slivers,
    );
  }
}

class _IosSnippetRow extends StatelessWidget {
  const _IosSnippetRow({required this.item, required this.scope});

  final IosSnippetItem item;
  final IosSnippetLibrary scope;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    final l10n = context.l10n;
    final cleanPreview = item.preview.replaceAll(RegExp(r'\s+'), ' ').trim();
    final previewText = cleanPreview.isEmpty ? '—' : cleanPreview;
    final primaryAction = scope.runSnippet ?? scope.editSnippet;

    final tagBadge = item.tags.isEmpty
        ? null
        : Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.2,
            ),
            decoration: ShapeDecoration(
              color: c.fill,
              shape: const StadiumBorder(),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              child: Text(
                item.tags.length == 1
                    ? item.tags.single
                    : '${item.tags.first} +${item.tags.length - 1}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: IosType.caption1.copyWith(color: c.secondaryLabel),
              ),
            ),
          );

    Widget buildRow({required bool inPreview}) => IosListRow(
      key: inPreview ? null : ValueKey('local_snippet_${item.id}'),
      minHeight: IosMetrics.hostRowHeight,
      leading: IosIconTile(icon: IosIcons.snippets, color: c.indigo),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      titleTrailing: tagBadge,
      subtitle: Text(previewText),
      monoSubtitle: true,
      trailing: inPreview || scope.copySnippet == null
          ? null
          : CupertinoButton(
              key: ValueKey('ios_snippet_copy_${item.id}'),
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(44),
              onPressed: scope.busy ? null : () => scope.copySnippet!(item.id),
              child: Icon(
                IosIcons.copy,
                color: c.tint,
                size: 20,
                semanticLabel: l10n.copy,
              ),
            ),
      accessory: scope.editSnippet != null
          ? IosRowAccessory.info
          : IosRowAccessory.none,
      infoKey: inPreview ? null : ValueKey('ios_snippet_info_${item.id}'),
      infoSemanticLabel: l10n.editSnippet,
      onInfo: scope.busy || scope.editSnippet == null
          ? null
          : () => scope.editSnippet!(item.id),
      enabled: !scope.busy,
      onTap: inPreview || scope.busy || primaryAction == null
          ? null
          : () {
              HapticFeedback.selectionClick().catchError((Object _) {});
              primaryAction(item.id);
            },
    );

    final contextActions = <Widget>[
      if (scope.runSnippet != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.connect,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.runSnippet!(item.id);
            },
            child: Text(l10n.reviewAndRun),
          ),
        ),
      for (final action in item.actions)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            key: ValueKey(action.id),
            trailingIcon: action.icon,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              action.run();
            },
            child: Text(action.label),
          ),
        ),
      if (scope.editSnippet != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            trailingIcon: IosIcons.edit,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.editSnippet!(item.id);
            },
            child: Text(l10n.editSnippet),
          ),
        ),
      if (scope.deleteSnippet != null)
        Builder(
          builder: (menuCtx) => CupertinoContextMenuAction(
            isDestructiveAction: true,
            trailingIcon: IosIcons.delete,
            onPressed: () {
              Navigator.of(menuCtx).pop();
              scope.deleteSnippet!(item.id);
            },
            child: Text(l10n.deleteSnippet),
          ),
        ),
    ];

    final Widget withContextMenu = contextActions.isEmpty
        ? buildRow(inPreview: false)
        : CupertinoContextMenu.builder(
            actions: contextActions,
            builder: (ctx, animation) {
              if (animation.value < CupertinoContextMenu.animationOpensAt) {
                return buildRow(inPreview: false);
              }
              final maxW = (MediaQuery.sizeOf(ctx).width - 40).clamp(
                240.0,
                360.0,
              );
              // A Center that fills the height would leave the menu none.
              return Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxW),
                  child: ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(IosMetrics.groupRadius),
                    child: Material(
                      color: c.cell,
                      child: SingleChildScrollView(
                        physics: const NeverScrollableScrollPhysics(),
                        child: buildRow(inPreview: true),
                      ),
                    ),
                  ),
                ),
              );
            },
          );

    return IosSwipeActionCell(
      enabled: !scope.busy,
      trailing: [
        if (scope.deleteSnippet != null)
          IosSwipeAction(
            key: ValueKey('ios_snippet_swipe_delete_${item.id}'),
            label: l10n.delete,
            icon: IosIcons.delete,
            color: c.destructive,
            destructive: true,
            onTap: () => scope.deleteSnippet!(item.id),
          ),
        if (scope.editSnippet != null)
          IosSwipeAction(
            key: ValueKey('ios_snippet_swipe_edit_${item.id}'),
            label: l10n.edit,
            icon: IosIcons.edit,
            color: c.gray,
            onTap: () => scope.editSnippet!(item.id),
          ),
      ],
      child: withContextMenu,
    );
  }
}

class _TagFilterPill extends StatelessWidget {
  const _TagFilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = IosColors.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick().catchError((Object _) {});
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: ShapeDecoration(
          color: selected ? c.tint : c.fill,
          shape: const StadiumBorder(),
        ),
        child: Text(
          label,
          style: IosType.footnote.copyWith(
            color: selected ? c.onTint : c.label,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
