import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../api/api_client.dart';
import '../../app_controller.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../group_color_name.dart';
import '../ios_native/ios_native.dart';

const _uuid = Uuid();

class ServerGroupEditorDialog extends StatefulWidget {
  const ServerGroupEditorDialog({
    super.key,
    required this.app,
    this.existing,
    this.iosSheet = false,
  });

  final bool iosSheet;

  final AppController app;
  final GroupRecord? existing;

  @override
  State<ServerGroupEditorDialog> createState() =>
      _ServerGroupEditorDialogState();
}

class _ServerGroupEditorDialogState extends State<ServerGroupEditorDialog> {
  late final String _groupId = widget.existing?.id ?? _uuid.v4();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String? _parentId = widget.existing?.parentId;
  late String? _defaultCredentialId = widget.existing?.defaultCredentialId;
  late int _color = widget.existing?.color ?? 0;
  bool _saving = false;
  String? _error;

  AppController get app => widget.app;
  late final Object _scope;
  Object get _currentScope =>
      (app.authScopeToken, app.vaultSelectionToken, app.currentVaultId);

  @override
  void initState() {
    super.initState();
    _scope = _currentScope;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    if (widget.iosSheet &&
        (app.workspaceLocked ||
            _scope != _currentScope ||
            app.activeVault?.canWrite != true)) {
      setState(() => _error = context.l10n.theWorkspaceChanged);
      return;
    }
    final group = GroupRecord(
      id: _groupId,
      name: _name.text.trim(),
      color: _color,
      parentId: _parentId,
      defaultCredentialId: _defaultCredentialId,
      manifest: widget.existing?.manifest,
    );
    final validation = app.validateGroup(group);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await app.saveGroup(group);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() => _error = groupMutationError(app, error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayColor = groupDisplayColor(_color);
    final colors = {...groupColorOptions, displayColor};
    final groups = [...app.groups]
      ..sort(
        (left, right) =>
            left.name.toLowerCase().compareTo(right.name.toLowerCase()),
      );
    final validParents = groups
        .where(
          (group) =>
              app.canUseGroupAsParent(groupId: _groupId, parentId: group.id),
        )
        .toList(growable: false);
    final currentParentMissing =
        _parentId != null &&
        !validParents.any((group) => group.id == _parentId);
    final currentCredentialMissing =
        _defaultCredentialId != null &&
        !app.credentials.any(
          (credential) => credential.id == _defaultCredentialId,
        );
    final canEdit = app.activeVault?.canWrite == true;

    if (widget.iosSheet) {
      final l10n = context.l10n;
      final before = widget.existing;
      final enabled = !_saving && canEdit;
      return IosSheetScaffold(
        title: before == null ? l10n.newHostGroup : l10n.editHostGroup,
        cancelKey: const ValueKey('server_group_cancel'),
        actionKey: const ValueKey('server_group_save'),
        actionLabel: l10n.save2,
        actionBusy: _saving,
        actionEnabled: enabled,
        onAction: _save,
        isDirty: () =>
            _name.text != (before?.name ?? '') ||
            _parentId != before?.parentId ||
            _color != (before?.color ?? 0) ||
            _defaultCredentialId != before?.defaultCredentialId,
        children: [
          IosListSection(
            footer: currentCredentialMissing
                ? l10n.thisGroupDefaultIsUnavailableChoose
                : null,
            children: [
              IosTextFieldRow(
                fieldKey: const ValueKey('server_group_name'),
                controller: _name,
                enabled: enabled,
                autofocus: before == null,
                inputFormatters: [LengthLimitingTextInputFormatter(128)],
                label: l10n.groupName3,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              IosPickerRow<String>(
                rowKey: const ValueKey('server_group_parent'),
                label: l10n.parentGroup2,
                value: _parentId ?? '',
                enabled: enabled,
                placeholder: currentParentMissing
                    ? l10n.unavailableParentChooseAgain
                    : null,
                options: [
                  IosPickerOption(value: '', label: l10n.topLevelGroup2),
                  for (final group in validParents)
                    IosPickerOption(value: group.id, label: group.name),
                ],
                onChanged: (value) => setState(() {
                  _parentId = value.isEmpty ? null : value;
                  _error = null;
                }),
              ),
              IosPickerRow<int>(
                rowKey: const ValueKey('server_group_color'),
                label: l10n.color2,
                value: displayColor,
                enabled: enabled,
                options: [
                  for (final color in colors)
                    IosPickerOption(
                      value: color,
                      label: color == 0
                          ? l10n.defaultLabel2
                          : groupColorName(l10n, color),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _color = value;
                  _error = null;
                }),
              ),
              IosPickerRow<String>(
                rowKey: const ValueKey('server_group_default_credential'),
                label: l10n.defaultSshCredential,
                value: _defaultCredentialId ?? '',
                placeholder: currentCredentialMissing
                    ? l10n.unavailableCredential
                    : null,
                enabled: enabled,
                options: [
                  IosPickerOption(value: '', label: l10n.noDefaultCredential2),
                  for (final credential in app.credentials)
                    IosPickerOption(
                      value: credential.id,
                      label: credential.name,
                    ),
                ],
                onChanged: (value) => setState(() {
                  _defaultCredentialId = value.isEmpty ? null : value;
                  _error = null;
                }),
              ),
            ],
          ),
          if (_error case final message?)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionHeaderInset,
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  key: const ValueKey('server_group_editor_error'),
                  style: IosType.footnote.copyWith(
                    color: IosColors.of(context).destructive,
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return AlertDialog(
      title: Text(
        widget.existing == null
            ? context.l10n.newHostGroup
            : context.l10n.editHostGroup,
      ),
      content: SizedBox(
        width: appDialogWidth(context, 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('server_group_name'),
                controller: _name,
                enabled: !_saving,
                autofocus: true,
                maxLength: 128,
                decoration: InputDecoration(labelText: context.l10n.groupName3),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_parent'),
                isExpanded: true,
                initialValue: _parentId,
                decoration: InputDecoration(
                  labelText: context.l10n.parentGroup2,
                ),
                items: [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text(context.l10n.topLevelGroup2),
                  ),
                  ...validParents.map(
                    (group) => DropdownMenuItem<String?>(
                      value: group.id,
                      child: Text(group.name),
                    ),
                  ),
                  if (currentParentMissing)
                    DropdownMenuItem<String?>(
                      value: _parentId,
                      child: Text(
                        context.l10n.unavailableParentChooseAgain,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _parentId = value;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_color'),
                isExpanded: true,
                initialValue: displayColor,
                decoration: InputDecoration(labelText: context.l10n.color2),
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
                                ? context.l10n.defaultLabel2
                                : groupColorName(context.l10n, color),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _color = value ?? 0;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String?>(
                borderRadius: dropdownRadius(context),
                key: const ValueKey('server_group_default_credential'),
                isExpanded: true,
                initialValue: _defaultCredentialId,
                decoration: InputDecoration(
                  labelText: context.l10n.defaultSshCredential,
                  helperText: currentCredentialMissing
                      ? context.l10n.thisGroupDefaultIsUnavailableChoose
                      : null,
                ),
                items: [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text(context.l10n.noDefaultCredential2),
                  ),
                  if (currentCredentialMissing)
                    DropdownMenuItem<String?>(
                      value: _defaultCredentialId,
                      enabled: false,
                      child: Text(
                        context.l10n.unavailableCredential,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ...app.credentials.map(
                    (credential) => DropdownMenuItem<String?>(
                      value: credential.id,
                      child: Text(credential.name),
                    ),
                  ),
                ],
                onChanged: _saving || !canEdit
                    ? null
                    : (value) => setState(() {
                        _defaultCredentialId = value;
                        _error = null;
                      }),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _error!,
                      key: const ValueKey('server_group_editor_error'),
                      style: TextStyle(color: context.palette.red),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('server_group_cancel'),
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          key: const ValueKey('server_group_save'),
          onPressed: _saving || !canEdit ? null : _save,
          child: Text(
            _saving ? context.l10n.saving : context.l10n.saveEncryptedGroup,
          ),
        ),
      ],
    );
  }
}

String groupMutationError(AppController app, Object error) {
  if (error is FormatException) return error.message.toString();
  if (error is ApiException && error.code == 'REVISION_CONFLICT') {
    return currentL10n.thisGroupChangedOnAnotherDevice;
  }
  return currentL10n.couldNotSaveThisGroupYour;
}
