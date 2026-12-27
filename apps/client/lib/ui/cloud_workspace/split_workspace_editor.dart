import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../domain/workspace_layout.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../surfaces.dart';
import '../workspace_widgets.dart';
import 'split_workspace_layout.dart';

const _uuid = Uuid();

Future<void> createSplitWorkspace(
  BuildContext context,
  AppController app,
) async {
  final vaultId = app.activeVault?.id;
  if (vaultId == null ||
      app.activeVault?.canWrite != true ||
      app.hosts.length < 2) {
    return;
  }
  final draft = await showAppDialog<_SplitWorkspaceDraft>(
    context: context,
    builder: (_) => _CreateSplitWorkspaceDialog(
      hosts: List<HostRecord>.unmodifiable(app.hosts),
    ),
  );
  if (draft == null || !context.mounted) return;
  if (app.activeVault?.id != vaultId ||
      app.activeVault?.canWrite != true ||
      _workspaceDraftHostIds(draft.layoutTree)
          .any((id) => !app.hosts.any((host) => host.id == id))) {
    showWorkspaceNotice(context, context.l10n.theVaultOrOneOfThe, error: true);
    return;
  }
  try {
    await app.saveWorkspaceLayout(
      name: draft.name,
      layoutTree: _workspaceDraftToLayoutNode(draft.layoutTree),
      activePaneId: draft.activePaneId,
    );
    if (context.mounted) {
      showWorkspaceNotice(
        context,
        context.l10n.splitWorkspaceSavedEncryptedToThis,
      );
    }
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

class _SplitWorkspaceDraft {
  const _SplitWorkspaceDraft({
    required this.name,
    required this.layoutTree,
    required this.activePaneId,
  });

  final String name;
  final _WorkspaceDraftNode layoutTree;
  final String activePaneId;
}

sealed class _WorkspaceDraftNode {
  const _WorkspaceDraftNode();
}

class _WorkspaceDraftTerminal extends _WorkspaceDraftNode {
  const _WorkspaceDraftTerminal({required this.paneId, required this.hostId});

  final String paneId;
  final String hostId;
}

class _WorkspaceDraftSplit extends _WorkspaceDraftNode {
  const _WorkspaceDraftSplit({
    required this.id,
    required this.axis,
    required this.ratioBasisPoints,
    required this.first,
    required this.second,
  });

  final String id;
  final WorkspaceSplitAxis axis;
  final int ratioBasisPoints;
  final _WorkspaceDraftNode first;
  final _WorkspaceDraftNode second;

  _WorkspaceDraftSplit copyWith({
    WorkspaceSplitAxis? axis,
    int? ratioBasisPoints,
    _WorkspaceDraftNode? first,
    _WorkspaceDraftNode? second,
  }) => _WorkspaceDraftSplit(
    id: id,
    axis: axis ?? this.axis,
    ratioBasisPoints: ratioBasisPoints ?? this.ratioBasisPoints,
    first: first ?? this.first,
    second: second ?? this.second,
  );
}

List<_WorkspaceDraftTerminal> _workspaceDraftTerminals(
  _WorkspaceDraftNode node,
) => switch (node) {
  _WorkspaceDraftTerminal() => [node],
  _WorkspaceDraftSplit() => [
    ..._workspaceDraftTerminals(node.first),
    ..._workspaceDraftTerminals(node.second),
  ],
};

List<_WorkspaceDraftSplit> _workspaceDraftSplits(_WorkspaceDraftNode node) =>
    switch (node) {
      _WorkspaceDraftTerminal() => const [],
      _WorkspaceDraftSplit() => [
        node,
        ..._workspaceDraftSplits(node.first),
        ..._workspaceDraftSplits(node.second),
      ],
    };

List<String> _workspaceDraftHostIds(_WorkspaceDraftNode node) =>
    _workspaceDraftTerminals(node).map((pane) => pane.hostId).toList();

WorkspaceLayoutNode _workspaceDraftToLayoutNode(_WorkspaceDraftNode node) =>
    switch (node) {
      _WorkspaceDraftTerminal() => WorkspaceTerminalNode(
        paneId: node.paneId,
        hostId: node.hostId,
      ),
      _WorkspaceDraftSplit() => WorkspaceSplitNode(
        axis: node.axis,
        splitRatioBasisPoints: node.ratioBasisPoints,
        first: _workspaceDraftToLayoutNode(node.first),
        second: _workspaceDraftToLayoutNode(node.second),
      ),
    };

_WorkspaceDraftNode _replaceWorkspaceDraftLeaf(
  _WorkspaceDraftNode node,
  String paneId,
  _WorkspaceDraftNode Function(_WorkspaceDraftTerminal leaf) replace,
) {
  if (node is _WorkspaceDraftTerminal) {
    return node.paneId == paneId ? replace(node) : node;
  }
  final split = node as _WorkspaceDraftSplit;
  final first = _replaceWorkspaceDraftLeaf(split.first, paneId, replace);
  if (!identical(first, split.first)) return split.copyWith(first: first);
  final second = _replaceWorkspaceDraftLeaf(split.second, paneId, replace);
  if (!identical(second, split.second)) return split.copyWith(second: second);
  return split;
}

_WorkspaceDraftNode? _removeWorkspaceDraftLeaf(
  _WorkspaceDraftNode node,
  String paneId,
) {
  if (node is _WorkspaceDraftTerminal) {
    return node.paneId == paneId ? null : node;
  }
  final split = node as _WorkspaceDraftSplit;
  if (split.first case final _WorkspaceDraftTerminal first
      when first.paneId == paneId) {
    return split.second;
  }
  if (split.second case final _WorkspaceDraftTerminal second
      when second.paneId == paneId) {
    return split.first;
  }
  final first = _removeWorkspaceDraftLeaf(split.first, paneId);
  final second = _removeWorkspaceDraftLeaf(split.second, paneId);
  if (first == null) return second;
  if (second == null) return first;
  return split.copyWith(first: first, second: second);
}

_WorkspaceDraftNode _updateWorkspaceDraftSplit(
  _WorkspaceDraftNode node,
  String splitId,
  _WorkspaceDraftSplit Function(_WorkspaceDraftSplit split) update,
) {
  if (node is _WorkspaceDraftTerminal) return node;
  final split = node as _WorkspaceDraftSplit;
  if (split.id == splitId) return update(split);
  return split.copyWith(
    first: _updateWorkspaceDraftSplit(split.first, splitId, update),
    second: _updateWorkspaceDraftSplit(split.second, splitId, update),
  );
}

class _CreateSplitWorkspaceDialog extends StatefulWidget {
  const _CreateSplitWorkspaceDialog({required this.hosts});

  final List<HostRecord> hosts;

  @override
  State<_CreateSplitWorkspaceDialog> createState() =>
      _CreateSplitWorkspaceDialogState();
}

class _CreateSplitWorkspaceDialogState
    extends State<_CreateSplitWorkspaceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late _WorkspaceDraftNode _layoutTree;
  late String _selectedPaneId;
  late String _activePaneId;
  WorkspaceSplitAxis _newSplitAxis = WorkspaceSplitAxis.horizontal;
  int _newSplitPercent = 50;

  HostRecord? _selectedHost(String? id) =>
      widget.hosts.where((host) => host.id == id).firstOrNull;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    final first = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: widget.hosts.first.id,
    );
    final second = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: widget.hosts[1].id,
    );
    final root = _WorkspaceDraftSplit(
      id: _uuid.v4(),
      axis: WorkspaceSplitAxis.horizontal,
      ratioBasisPoints: 5000,
      first: first,
      second: second,
    );
    _layoutTree = root;
    _selectedPaneId = first.paneId;
    _activePaneId = first.paneId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _addPane() {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length >= maxWorkspacePanes) return;
    final selected = leaves
        .where((leaf) => leaf.paneId == _selectedPaneId)
        .firstOrNull;
    if (selected == null) return;
    final availableHosts = widget.hosts;
    if (availableHosts.isEmpty) return;
    final selectedHostIndex = availableHosts.indexWhere(
      (host) => host.id == selected.hostId,
    );
    final nextHost =
        availableHosts[(selectedHostIndex + 1) % availableHosts.length];
    final added = _WorkspaceDraftTerminal(
      paneId: _uuid.v4(),
      hostId: nextHost.id,
    );
    final split = _WorkspaceDraftSplit(
      id: _uuid.v4(),
      axis: _newSplitAxis,
      ratioBasisPoints: _newSplitPercent * 100,
      first: selected,
      second: added,
    );
    final replaced = _replaceWorkspaceDraftLeaf(
      _layoutTree,
      selected.paneId,
      (_) => split,
    );
    setState(() {
      _layoutTree = replaced;
      _selectedPaneId = added.paneId;
    });
  }

  void _removePane(String paneId) {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length <= 2) return;
    final updated = _removeWorkspaceDraftLeaf(_layoutTree, paneId);
    if (updated == null) return;
    final remaining = _workspaceDraftTerminals(updated);
    setState(() {
      _layoutTree = updated;
      if (paneId == _selectedPaneId) _selectedPaneId = remaining.first.paneId;
      if (paneId == _activePaneId) _activePaneId = remaining.first.paneId;
    });
  }

  void _changePaneHost(String paneId, String? hostId) {
    if (hostId == null) return;
    final updated = _replaceWorkspaceDraftLeaf(
      _layoutTree,
      paneId,
      (leaf) => _WorkspaceDraftTerminal(paneId: leaf.paneId, hostId: hostId),
    );
    setState(() => _layoutTree = updated);
  }

  void _changeSplitAxis(String splitId, WorkspaceSplitAxis? axis) {
    if (axis == null) return;
    setState(() {
      _layoutTree = _updateWorkspaceDraftSplit(
        _layoutTree,
        splitId,
        (split) => split.copyWith(axis: axis),
      );
    });
  }

  void _changeSplitRatio(String splitId, String? value) {
    final percent = int.tryParse(value?.trim() ?? '');
    if (percent == null || percent < 25 || percent > 75) return;
    setState(() {
      _layoutTree = _updateWorkspaceDraftSplit(
        _layoutTree,
        splitId,
        (split) => split.copyWith(ratioBasisPoints: percent * 100),
      );
    });
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final leaves = _workspaceDraftTerminals(_layoutTree);
    if (leaves.length < 2 ||
        leaves.length > maxWorkspacePanes ||
        !leaves.any((leaf) => leaf.paneId == _activePaneId)) {
      return;
    }
    Navigator.of(context).pop(
      _SplitWorkspaceDraft(
        name: _nameController.text.trim(),
        layoutTree: _layoutTree,
        activePaneId: _activePaneId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final leaves = _workspaceDraftTerminals(_layoutTree);
    final splits = _workspaceDraftSplits(_layoutTree);
    final canAddPane = leaves.length < maxWorkspacePanes;
    final previewNode = _layoutTree;
    // A phone stacks each pane's and divider's controls.
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return AlertDialog(
      title: Text(context.l10n.createSplitWorkspace),
      content: SizedBox(
        width: appDialogWidth(context, 690),
        child: Form(
          key: _formKey,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.72,
            ),
            child: SingleChildScrollView(
              // Room for the first field's floating label.
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    key: const ValueKey('workspace-split-name'),
                    controller: _nameController,
                    autofocus: true,
                    maxLength: 256,
                    textCapitalization: TextCapitalization.none,
                    decoration: InputDecoration(
                      labelText: context.l10n.workspaceName,
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? context.l10n.enterAWorkspaceName
                        : null,
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      context.l10n.terminalPanesCountMaxworkspacepanes(
                        leaves.length,
                        maxWorkspacePanes,
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  for (final (index, pane) in leaves.indexed) ...[
                    Container(
                      key: ValueKey('workspace-split-pane-${pane.paneId}'),
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.fromLTRB(8, 3, 5, 3),
                      decoration: BoxDecoration(
                        color: _selectedPaneId == pane.paneId
                            ? context.palette.tinted(
                                context.palette.teal,
                                base: workspaceBlockFill(context),
                                strength: .18,
                              )
                            : workspaceBlockFill(context),
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                      ),
                      child: Builder(
                        builder: (context) {
                          final target = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextButton.icon(
                                key: ValueKey(
                                  'workspace-split-target-pane-$index',
                                ),
                                onPressed: () => setState(
                                  () => _selectedPaneId = pane.paneId,
                                ),
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(0, 30),
                                  alignment: Alignment.centerLeft,
                                ),
                                icon: Icon(
                                  _selectedPaneId == pane.paneId
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked,
                                  size: 15,
                                ),
                                label: Text(
                                  context.l10n.paneValuevalue(index + 1),
                                ),
                              ),
                              if (_activePaneId == pane.paneId)
                                Text(
                                  context.l10n.activePane,
                                  style: TextStyle(
                                    fontSize: 9,
                                    color: context.palette.teal,
                                  ),
                                ),
                            ],
                          );
                          final picker = KeyedSubtree(
                            key: ValueKey(
                              'workspace-split-host-${pane.paneId}',
                            ),
                            child: DropdownButtonFormField<String>(
                              borderRadius: dropdownRadius(context),
                              key: ValueKey(
                                index == 0
                                    ? 'workspace-split-first-host'
                                    : index == 1
                                    ? 'workspace-split-second-host'
                                    : 'workspace-tree-host-field-$index',
                              ),
                              initialValue: pane.hostId,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: context.l10n.hostPaneValuevalue(
                                  index + 1,
                                ),
                              ),
                              items: widget.hosts
                                  .map(
                                    (host) => DropdownMenuItem(
                                      value: host.id,
                                      child: Text(
                                        '${host.name} · ${host.endpoint}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  )
                                  .toList(growable: false),
                              onChanged: (value) =>
                                  _changePaneHost(pane.paneId, value),
                              validator: (value) => value == null
                                  ? context.l10n.chooseAHostForPaneValuevalue(
                                      index + 1,
                                    )
                                  : null,
                            ),
                          );
                          final remove = IconButton(
                            key: ValueKey('workspace-tree-remove-pane-$index'),
                            tooltip: leaves.length <= 2
                                ? context.l10n.aSplitWorkspaceNeedsAtLeast
                                : context.l10n.removePaneValuevalue(index + 1),
                            onPressed: leaves.length <= 2
                                ? null
                                : () => _removePane(pane.paneId),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          );
                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(child: target),
                                    remove,
                                  ],
                                ),
                                const SizedBox(height: 6),
                                picker,
                                const SizedBox(height: 5),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              SizedBox(width: 94, child: target),
                              const SizedBox(width: 7),
                              Expanded(child: picker),
                              const SizedBox(width: 5),
                              remove,
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          borderRadius: dropdownRadius(context),
                          key: const ValueKey('workspace-split-active-pane'),
                          initialValue: _activePaneId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: context.l10n.activePane,
                          ),
                          items: [
                            for (final (index, pane) in leaves.indexed)
                              DropdownMenuItem(
                                value: pane.paneId,
                                child: Text(
                                  context.l10n.paneValuevalueValuevalue2(
                                    index + 1,
                                    _selectedHost(pane.hostId)?.name ??
                                        context.l10n.missingHost,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _activePaneId = value);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 11),
                  for (final (index, split) in splits.indexed)
                    Container(
                      key: ValueKey('workspace-split-editor-${split.id}'),
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                      margin: const EdgeInsets.only(top: 5),
                      decoration: BoxDecoration(
                        color: workspaceBlockFill(context),
                        borderRadius: BorderRadius.circular(
                          AppDensity.of(context).radiusMd,
                        ),
                      ),
                      child: Builder(
                        builder: (context) {
                          final title = Text(
                            context.l10n.splitValuevalue(index + 1),
                            style: const TextStyle(fontSize: 11),
                          );
                          final axis = KeyedSubtree(
                            key: ValueKey(
                              'workspace-split-axis-editor-${split.id}',
                            ),
                            child: DropdownButtonFormField<WorkspaceSplitAxis>(
                              borderRadius: dropdownRadius(context),
                              key: ValueKey(
                                index == 0
                                    ? 'workspace-split-axis'
                                    : 'workspace-split-axis-${split.id}',
                              ),
                              initialValue: split.axis,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: context.l10n.direction,
                              ),
                              items: [
                                DropdownMenuItem(
                                  value: WorkspaceSplitAxis.horizontal,
                                  child: Text(context.l10n.sideBySideLeftRight),
                                ),
                                DropdownMenuItem(
                                  value: WorkspaceSplitAxis.vertical,
                                  child: Text(context.l10n.stackedTopBottom),
                                ),
                              ],
                              onChanged: (axis) =>
                                  _changeSplitAxis(split.id, axis),
                            ),
                          );
                          final ratio = KeyedSubtree(
                            key: ValueKey(
                              'workspace-split-ratio-editor-${split.id}',
                            ),
                            child: TextFormField(
                              key: ValueKey(
                                index == 0
                                    ? 'workspace-split-ratio'
                                    : 'workspace-split-ratio-${split.id}',
                              ),
                              initialValue: '${split.ratioBasisPoints ~/ 100}',
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              decoration: InputDecoration(
                                labelText: context.l10n.firstChild,
                                helperText: '25–75%',
                                suffixText: '%',
                              ),
                              onChanged: (value) =>
                                  _changeSplitRatio(split.id, value),
                              validator: (value) {
                                final percent = int.tryParse(
                                  value?.trim() ?? '',
                                );
                                if (percent == null) {
                                  return context.l10n.enterAWholeNumberPercent;
                                }
                                if (percent < 25 || percent > 75) {
                                  return context.l10n.choose2575;
                                }
                                return null;
                              },
                            ),
                          );
                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                title,
                                const SizedBox(height: 10),
                                axis,
                                const SizedBox(height: 10),
                                ratio,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              SizedBox(width: 72, child: title),
                              Expanded(child: axis),
                              const SizedBox(width: 8),
                              SizedBox(width: 145, child: ratio),
                            ],
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      DropdownWell(
                        child: DropdownButton<WorkspaceSplitAxis>(
                          borderRadius: dropdownRadius(context),
                          key: const ValueKey('workspace-split-new-axis'),
                          isDense: true,
                          isExpanded: narrow,
                          value: _newSplitAxis,
                          onChanged: (axis) {
                            if (axis != null) {
                              setState(() => _newSplitAxis = axis);
                            }
                          },
                          items: [
                            DropdownMenuItem(
                              value: WorkspaceSplitAxis.horizontal,
                              child: Text(context.l10n.newSplitSideBySide),
                            ),
                            DropdownMenuItem(
                              value: WorkspaceSplitAxis.vertical,
                              child: Text(context.l10n.newSplitStacked),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 112,
                        child: TextFormField(
                          key: const ValueKey('workspace-split-new-ratio'),
                          initialValue: '50',
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: InputDecoration(
                            labelText: context.l10n.newFirstChild,
                            suffixText: '%',
                          ),
                          onChanged: (value) {
                            final percent = int.tryParse(value);
                            if (percent != null &&
                                percent >= 25 &&
                                percent <= 75) {
                              _newSplitPercent = percent;
                            }
                          },
                          validator: (value) {
                            final percent = int.tryParse(value?.trim() ?? '');
                            if (percent == null ||
                                percent < 25 ||
                                percent > 75) {
                              return context.l10n.choose2575;
                            }
                            return null;
                          },
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('workspace-split-add-pane'),
                        onPressed: canAddPane ? _addPane : null,
                        icon: const Icon(Icons.call_split_rounded, size: 16),
                        label: Text(context.l10n.splitSelectedPane),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        Icons.visibility_outlined,
                        size: 16,
                        color: context.palette.muted,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          context.l10n.disconnectedRecursivePreview,
                          style: TextStyle(
                            fontSize: 11,
                            color: context.palette.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  SizedBox(
                    height: 230,
                    child: _WorkspaceDraftTreePreview(
                      key: const ValueKey('workspace-split-draft-preview'),
                      node: previewNode,
                      hosts: widget.hosts,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton.icon(
          key: const ValueKey('workspace-split-save'),
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined),
          label: Text(context.l10n.saveSplitWorkspace),
        ),
      ],
    );
  }
}

class _SplitPreviewHostCard extends StatelessWidget {
  const _SplitPreviewHostCard({required this.title, required this.host});

  final String title;
  final HostRecord? host;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final decoration = BoxDecoration(
        color: workspaceBlockFill(context),
        borderRadius: BorderRadius.circular(
          math.min(
            workspaceBlockRadius(context),
            math.min(constraints.maxWidth, constraints.maxHeight) / 2,
          ),
        ),
      );
      // Too small for the labels (many panes): only the pane title, scaled
      // down to fit.
      if (constraints.maxWidth < 56 || constraints.maxHeight < 58) {
        return Container(
          decoration: decoration,
          alignment: Alignment.center,
          padding: EdgeInsets.all(
            math.min(
              4,
              math.min(constraints.maxWidth, constraints.maxHeight) / 6,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title,
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: context.palette.teal,
              ),
            ),
          ),
        );
      }
      return _roomy(context, decoration);
    },
  );

  Widget _roomy(BuildContext context, BoxDecoration decoration) => Container(
    padding: const EdgeInsets.all(6),
    decoration: decoration,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: context.palette.teal,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          host?.name ?? context.l10n.chooseAHost,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        if (host != null)
          Text(
            host!.endpoint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: context.palette.muted),
          ),
      ],
    ),
  );
}

class _WorkspaceDraftTreePreview extends StatelessWidget {
  const _WorkspaceDraftTreePreview({
    required this.node,
    required this.hosts,
    super.key,
  });

  final _WorkspaceDraftNode node;
  final List<HostRecord> hosts;

  @override
  Widget build(BuildContext context) {
    final leaves = _workspaceDraftTerminals(node);
    final rootSplit = node is _WorkspaceDraftSplit
        ? node as _WorkspaceDraftSplit
        : null;
    final singleSplit =
        rootSplit != null &&
        leaves.length == 2 &&
        rootSplit.first is _WorkspaceDraftTerminal &&
        rootSplit.second is _WorkspaceDraftTerminal;
    final rootRatio = rootSplit?.ratioBasisPoints ?? 5000;
    var splitIndex = 0;
    Widget buildNode(_WorkspaceDraftNode current) {
      if (current is _WorkspaceDraftTerminal) {
        final index = leaves.indexWhere(
          (leaf) => leaf.paneId == current.paneId,
        );
        final host = hosts
            .where((item) => item.id == current.hostId)
            .firstOrNull;
        final title = singleSplit
            ? context.l10n.paneValuevalueValuevalue22(
                index + 1,
                index == 0 ? rootRatio ~/ 100 : 100 - rootRatio ~/ 100,
              )
            : context.l10n.paneValuevalue(index + 1);
        return _SplitPreviewHostCard(title: title, host: host);
      }
      final split = current as _WorkspaceDraftSplit;
      final index = splitIndex++;
      return SplitWorkspaceLayoutPreview(
        keyPrefix: index == 0
            ? 'workspace-split'
            : 'workspace-split-nested-$index',
        axis: split.axis,
        ratioBasisPoints: split.ratioBasisPoints,
        firstPane: buildNode(split.first),
        secondPane: buildNode(split.second),
      );
    }

    return buildNode(node);
  }
}
