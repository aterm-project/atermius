part of '../local_profile_flow.dart';

extension _IosLocalProfileSecurity on _LocalProfileFlowState {
  // The iPad keeps its sidebar and uses the same profile forms as iPhone.
  bool _iosProfileForms(BuildContext context) =>
      !kIsWeb &&
      widget.workspaceMode != WorkspaceMode.server &&
      isIosWorkspace(context);

  Future<void> _createIosKeychainProfile() async {
    if (_activeProfile != null || !_iosProfileForms(context)) return;
    final generation = _beginOperation();
    if (generation < 0) return;
    _createPassword.clear();
    _unlockPassword.clear();
    UnlockedLocalProfile? created;
    try {
      created = await widget.service.createIosKeychainProfile(
        initializeVault: (profile) async {
          final database = await _databaseFactory(
            profile,
            mode: LocalVaultOpenMode.createNew,
          );
          await database.close();
        },
      );
      if (!_isCurrentOperation(generation)) return;
      final id = created.record.profileId;
      await _activate(
        created,
        generation,
        vaultOpenMode: LocalVaultOpenMode.openExisting,
      );
      created = null;
      if (_isCurrentOperation(generation)) {
        _iosSetState(
          () => _deviceManagedProfiles = {..._deviceManagedProfiles, id},
        );
      }
    } on DatabaseRecoveryRequiredException {
      if (_isCurrentOperation(generation)) _requireDatabaseReload();
    } on Object {
      if (_isCurrentOperation(generation)) {
        await _refreshProfiles();
        if (_isCurrentOperation(generation)) {
          _iosSetState(
            () => _pageError = context.l10n.couldntSafelySaveTheDeviceUnlock,
          );
        }
      }
    } finally {
      await created?.lock();
      _finishOperation(generation);
    }
  }

  Future<void> _deleteIosProfile(LocalProfileRecord record) async {
    if (_busy || _activeProfile != null || !_iosProfileForms(context)) return;
    final service = widget.service;
    final icloud = widget.workspaceMode == WorkspaceMode.icloud;
    final l10n = context.l10n;
    final label = l10n.localProfileSubstring2(record.profileId.substring(0, 8));
    final warning = context._iosLocalText(
      '此配置在本机的主机、凭据、快捷命令和其他数据将永久删除，无法撤销。',
      'Permanently delete all hosts, credentials, snippets and other data in this profile on this device? This cannot be undone.',
      'この端末でこのプロファイルのホスト、認証情報、スニペットなどをすべて削除します。元に戻せません。',
      'Все хосты, учётные данные, сниппеты и другие данные этого профиля на устройстве будут безвозвратно удалены.',
    );
    final remote = icloud
        ? context._iosLocalText(
            'iCloud 中的数据会保留，重新同步后可能再次出现。',
            'Data in iCloud will remain and may reappear after syncing.',
            'iCloud のデータは残り、同期後に再び表示される場合があります。',
            'Данные в iCloud сохранятся и могут снова появиться после синхронизации.',
          )
        : '';
    final confirmed = await showIosDestructiveConfirm(
      context,
      title: label,
      message: [
        l10n.createdFormatdate(_formatDate(record.createdAt)),
        warning,
        if (icloud) remote,
      ].join('\n\n'),
      action: l10n.permanentlyPurge,
      actionKey: const ValueKey('local_profile_delete_confirm'),
    );
    if (!confirmed ||
        !mounted ||
        _disposing ||
        _activeProfile != null ||
        !identical(service, widget.service)) {
      return;
    }
    final generation = _beginOperation();
    if (generation < 0) return;
    _unlockPassword.clear();
    try {
      await service.deleteLockedIosProfile(
        record,
        removeVault: (id) => deleteIosVaultFiles(id, icloud: icloud),
      );
      if (_isCurrentOperation(generation)) {
        _iosSetState(() => _selectedProfile = null);
      }
    } on Object {
      if (_isCurrentOperation(generation)) {
        _iosSetState(() => _pageError = context.l10n.localProfileCleanupFailed);
      }
    } finally {
      if (_isCurrentOperation(generation)) await _refreshProfiles();
      _finishOperation(generation);
    }
  }
}

// Keep new, iOS-only wording here until the shared translation catalogs can
// be updated together. Prefer existing localized labels wherever available.
extension _IosLocalText on BuildContext {
  String _iosLocalText(String zh, String en, String ja, String ru) =>
      switch (Localizations.localeOf(this).languageCode) {
        'zh' => zh,
        'ja' => ja,
        'ru' => ru,
        _ => en,
      };

  String get _skipPassword => _iosLocalText(
    '跳过密码，使用系统钥匙串',
    'Skip password and use Keychain',
    'パスワードを省略してキーチェーンを使用',
    'Без пароля, со Связкой ключей',
  );
  String get _removePassword => _iosLocalText(
    '移除主密码',
    'Remove master password',
    'マスターパスワードを解除',
    'Удалить мастер-пароль',
  );
}

class _IosLocalPasswordSheet extends StatefulWidget {
  const _IosLocalPasswordSheet({
    required this.deviceManaged,
    required this.onSave,
  });
  final bool deviceManaged;
  final Future<bool> Function(String? current, String? replacement) onSave;

  @override
  State<_IosLocalPasswordSheet> createState() => _IosLocalPasswordSheetState();
}

class _IosLocalPasswordSheetState extends State<_IosLocalPasswordSheet> {
  final _current = TextEditingController();
  final _replacement = TextEditingController();
  final _confirmation = TextEditingController();
  bool _saving = false;
  bool _remove = false;
  String? _error;

  @override
  void dispose() {
    for (final field in [_current, _replacement, _confirmation]) {
      field.clear();
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final l10n = context.l10n;
    final current = widget.deviceManaged ? null : _current.text;
    final replacement = _remove ? null : _replacement.text;
    const minimum = LocalProfileService.minimumPasswordLength;
    final error = switch ((current, replacement)) {
      (final String value, _) when value.length < minimum =>
        l10n.theCurrentMasterPasswordMustBe,
      (_, final String value) when value.length < minimum =>
        l10n.theNewMasterPasswordMustContain,
      (_, final String value) when value != _confirmation.text =>
        l10n.theNewMasterPasswordsDoNot,
      _ when current == replacement => l10n.chooseANewMasterPasswordDifferent,
      _ => null,
    };
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    if (_remove) {
      final confirmed = await showIosDestructiveConfirm(
        context,
        action: context._removePassword,
        actionKey: const ValueKey('local_profile_remove_confirm'),
        message: l10n.thisWorkspaceIsProtectedByThe,
      );
      if (!confirmed || !mounted) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.onSave(current, replacement);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop(true);
    } else {
      _current.clear();
      setState(() {
        _saving = false;
        _error = l10n.couldntChangeTheMasterPassword;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: !_saving,
      child: IosSheetScaffold(
        title: widget.deviceManaged
            ? l10n.setLocalProfilePassword
            : l10n.changeLocalProfilePassword,
        actionKey: const ValueKey('local_profile_save_password'),
        actionLabel: l10n.save,
        onAction: _save,
        actionBusy: _saving,
        onCancel: () {
          if (!_saving) Navigator.of(context).pop();
        },
        children: [
          if (!widget.deviceManaged)
            IosListSection(
              children: [
                IosTextFieldRow(
                  fieldKey: const ValueKey('local_profile_current_password'),
                  controller: _current,
                  secret: true,
                  placeholder: l10n.currentMasterPassword,
                  autofillHints: const [AutofillHints.password],
                  enabled: !_saving,
                  autofocus: true,
                ),
                IosSwitchRow(
                  switchKey: const ValueKey('local_profile_remove_password'),
                  label: context._removePassword,
                  subtitle: context._iosLocalText(
                    '改用此设备的系统钥匙串保护',
                    'Use Keychain on this device',
                    'この端末のキーチェーンで保護',
                    'Использовать Связку ключей на устройстве',
                  ),
                  value: _remove,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() {
                          _remove = value;
                          _error = null;
                          _replacement.clear();
                          _confirmation.clear();
                        }),
                ),
              ],
            ),
          if (!_remove)
            IosListSection(
              children: [
                IosTextFieldRow(
                  fieldKey: const ValueKey('local_profile_new_password'),
                  controller: _replacement,
                  secret: true,
                  placeholder: l10n.newMasterPassword12Characters,
                  autofillHints: const [AutofillHints.newPassword],
                  enabled: !_saving,
                  autofocus: widget.deviceManaged,
                ),
                IosTextFieldRow(
                  fieldKey: const ValueKey('local_profile_confirm_password'),
                  controller: _confirmation,
                  secret: true,
                  placeholder: l10n.confirmNewMasterPassword,
                  autofillHints: const [AutofillHints.newPassword],
                  enabled: !_saving,
                  onSubmitted: (_) => _save(),
                ),
              ],
            ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: IosMetrics.sectionHeaderInset,
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: IosType.footnote.copyWith(
                    color: IosColors.of(context).destructive,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
