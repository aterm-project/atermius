import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_host_repository.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../group_color_name.dart';

class LocalGroupEditorDialog extends StatefulWidget {
  const LocalGroupEditorDialog({
    super.key,
    required this.groups,
    required this.credentials,
    this.existing,
  });

  final List<LocalGroupRecord> groups;
  final List<LocalCredentialSummary> credentials;
  final GroupRecord? existing;

  @override
  State<LocalGroupEditorDialog> createState() => _LocalGroupEditorDialogState();
}

class _LocalGroupEditorDialogState extends State<LocalGroupEditorDialog> {
  final _uuid = const Uuid();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String _parentId = widget.existing?.parentId ?? '';
  late String _defaultCredentialId = widget.existing?.defaultCredentialId ?? '';
  late int _color = widget.existing?.color ?? 0;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool _wouldCreateCycle(String candidateParentId) {
    final existingId = widget.existing?.id;
    if (existingId == null) return false;
    if (candidateParentId == existingId) return true;
    final byId = {for (final group in widget.groups) group.id: group};
    var cursor = byId[candidateParentId]?.parentId;
    final visited = <String>{candidateParentId};
    while (cursor != null && visited.add(cursor)) {
      if (cursor == existingId) return true;
      cursor = byId[cursor]?.parentId;
    }
    return false;
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = context.l10n.enterAGroupName);
      return;
    }
    if (_parentId.isNotEmpty && _wouldCreateCycle(_parentId)) {
      setState(() => _error = context.l10n.aGroupCantBeMovedInto);
      return;
    }
    Navigator.pop(
      context,
      GroupRecord(
        id: widget.existing?.id ?? _uuid.v4(),
        name: name,
        color: _color,
        parentId: _parentId.isEmpty ? null : _parentId,
        defaultCredentialId: _defaultCredentialId.isEmpty
            ? null
            : _defaultCredentialId,
        manifest: widget.existing?.manifest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayColor = groupDisplayColor(_color);
    final colors = {...groupColorOptions, displayColor};
    final parents =
        widget.groups.where((group) => !_wouldCreateCycle(group.id)).toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    return AlertDialog(
      title: Text(
        widget.existing == null
            ? context.l10n.addLocalGroup
            : context.l10n.editLocalGroup,
      ),
      scrollable: true,
      content: SizedBox(
        width: appDialogWidth(context, 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('local_group_name'),
              controller: _name,
              autofocus: true,
              maxLength: 128,
              decoration: InputDecoration(labelText: context.l10n.groupName2),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_parent'),
              isExpanded: true,
              initialValue: _parentId,
              decoration: InputDecoration(labelText: context.l10n.parentGroup),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(context.l10n.topLevelGroup),
                ),
                ...parents.map(
                  (group) => DropdownMenuItem(
                    value: group.id,
                    child: Text(group.name, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (_parentId.isNotEmpty &&
                    !parents.any((group) => group.id == _parentId))
                  DropdownMenuItem(
                    value: _parentId,
                    child: Text(context.l10n.previousParentUnavailable),
                  ),
              ],
              onChanged: (value) => setState(() => _parentId = value ?? ''),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_default_credential'),
              initialValue: _defaultCredentialId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: context.l10n.defaultCredential,
              ),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(context.l10n.noDefaultCredential),
                ),
                ...widget.credentials.map(
                  (credential) => DropdownMenuItem(
                    value: credential.id,
                    child: Text(
                      '${credential.name} · ${credential.username} · ${credential.kind == AuthKind.password ? context.l10n.password2 : context.l10n.sshPrivateKey}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (_defaultCredentialId.isNotEmpty &&
                    !widget.credentials.any(
                      (credential) => credential.id == _defaultCredentialId,
                    ))
                  DropdownMenuItem(
                    value: _defaultCredentialId,
                    child: Text(
                      context.l10n.previousDefaultCredentialUnavailable,
                    ),
                  ),
              ],
              onChanged: (value) => setState(() {
                _defaultCredentialId = value ?? '';
              }),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<int>(
              borderRadius: dropdownRadius(context),
              key: const ValueKey('local_group_color'),
              initialValue: displayColor,
              decoration: InputDecoration(labelText: context.l10n.color),
              items: [
                for (final color in colors)
                  DropdownMenuItem(
                    value: color,
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 10,
                          backgroundColor: color == 0
                              ? context.palette.surfaceRaised
                              : Color(0xFF000000 | color),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          color == 0
                              ? context.l10n.defaultLabel
                              : groupColorName(context.l10n, color),
                        ),
                      ],
                    ),
                  ),
              ],
              onChanged: (value) => setState(() => _color = value ?? 0),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    key: const ValueKey('local_group_editor_error'),
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('local_group_cancel'),
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('local_group_save'),
          onPressed: _save,
          child: Text(context.l10n.saveGroup),
        ),
      ],
    );
  }
}
