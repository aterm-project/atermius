import 'dart:convert';

import 'package:flutter/material.dart';

import '../../archive/local_profile_archive.dart';
import '../../l10n/l10n.dart';
import '../../storage/local_profile_service.dart';
import '../app_density.dart';
import '../app_theme.dart';
import '../password_field.dart';

class LocalArchivePasswordDialog extends StatefulWidget {
  const LocalArchivePasswordDialog({
    super.key,
    required this.confirm,
    required this.creating,
  });

  final bool confirm;
  final bool creating;

  @override
  State<LocalArchivePasswordDialog> createState() =>
      _LocalArchivePasswordDialogState();
}

class _LocalArchivePasswordDialogState
    extends State<LocalArchivePasswordDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.clear();
    _confirmation.clear();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  void _continue() {
    final value = _password.text;
    if (value.length > LocalProfileArchiveCodec.maxPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseCanBe);
      return;
    }
    final passwordBytes = utf8.encode(value);
    final passwordLength = passwordBytes.length;
    passwordBytes.fillRange(0, passwordBytes.length, 0);
    if (passwordLength > LocalProfileArchiveCodec.maxPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseCanBe);
      return;
    }
    if (passwordLength < LocalProfileArchiveCodec.minPasswordUtf8Bytes) {
      setState(() => _error = context.l10n.theLocalArchivePassphraseMustBe);
      return;
    }
    if (widget.confirm && value != _confirmation.text) {
      setState(() => _error = context.l10n.theLocalArchivePassphrasesDontMatch);
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.creating
          ? context.l10n.setLocalArchivePassphrase
          : context.l10n.enterLocalArchivePassphrase,
    ),
    scrollable: true,
    content: SizedBox(
      width: appDialogWidth(context, 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PasswordField(
            fieldKey: const ValueKey('local_archive_password'),
            controller: _password,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.l10n.localArchivePassphrase,
            ),
          ),
          if (widget.confirm) ...[
            const SizedBox(height: 10),
            PasswordField(
              fieldKey: const ValueKey('local_archive_password_confirm'),
              controller: _confirmation,
              decoration: InputDecoration(
                labelText: context.l10n.confirmLocalArchivePassphrase,
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error!,
                style: TextStyle(color: context.palette.red),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.l10n.thisPassphraseIsSeparateFromThe,
              style: const TextStyle(fontSize: 12, height: 1.4),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        key: const ValueKey('local_archive_password_continue'),
        onPressed: _continue,
        child: Text(context.l10n.continueLabel2),
      ),
    ],
  );
}

class LocalProfilePasswordDialog extends StatefulWidget {
  const LocalProfilePasswordDialog({
    super.key,
    required this.deviceManaged,
    required this.onSave,
  });

  final bool deviceManaged;
  final Future<bool> Function(String? current, String replacement) onSave;

  @override
  State<LocalProfilePasswordDialog> createState() =>
      _LocalProfilePasswordDialogState();
}

class _LocalProfilePasswordDialogState
    extends State<LocalProfilePasswordDialog> {
  final _current = TextEditingController();
  final _replacement = TextEditingController();
  final _confirmation = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _replacement.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final l10n = context.l10n;
    final current = widget.deviceManaged ? null : _current.text;
    final replacement = _replacement.text;
    const minimum = LocalProfileService.minimumPasswordLength;
    final error = switch ((current, replacement)) {
      (final String current, _) when current.length < minimum =>
        l10n.theCurrentMasterPasswordMustBe,
      (_, final replacement) when replacement.length < minimum =>
        l10n.theNewMasterPasswordMustContain,
      _ when replacement != _confirmation.text =>
        l10n.theNewMasterPasswordsDoNot,
      _ when current == replacement => l10n.chooseANewMasterPasswordDifferent,
      _ => null,
    };
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    _current.clear();
    _replacement.clear();
    _confirmation.clear();
    final saved = await widget.onSave(current, replacement);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _saving = false;
        _error = context.l10n.couldntChangeTheMasterPassword;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          widget.deviceManaged
              ? l10n.setLocalProfilePassword
              : l10n.changeLocalProfilePassword,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.deviceManaged) ...[
              PasswordField(
                fieldKey: const ValueKey('local_profile_current_password'),
                controller: _current,
                autofocus: true,
                enabled: !_saving,
                decoration: InputDecoration(
                  labelText: l10n.currentMasterPassword,
                ),
              ),
              const SizedBox(height: 12),
            ],
            PasswordField(
              fieldKey: const ValueKey('local_profile_new_password'),
              controller: _replacement,
              autofocus: widget.deviceManaged,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: l10n.newMasterPassword12Characters,
              ),
            ),
            const SizedBox(height: 12),
            PasswordField(
              fieldKey: const ValueKey('local_profile_confirm_password'),
              controller: _confirmation,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: l10n.confirmNewMasterPassword,
              ),
              onSubmitted: (_) => _save(),
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            if (_saving) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('local_profile_save_password'),
            onPressed: _saving ? null : _save,
            child: Text(l10n.save),
          ),
        ],
      ),
    );
  }
}
