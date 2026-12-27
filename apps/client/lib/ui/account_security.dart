import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../l10n/l10n.dart';
import 'account_mfa_panel.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'password_field.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'workspace_widgets.dart';

class AccountSecuritySection extends StatelessWidget {
  const AccountSecuritySection({required this.app, super.key});

  final AppController app;

  @override
  Widget build(BuildContext context) => SettingsCards(
    children: [
      _AccountPasswordPanel(app: app),
      AccountMfaPanel(app: app),
      _AccountRecoveryPanel(app: app),
      _AccountDeletionPanel(app: app),
    ],
  );
}

class _AccountRecoveryPanel extends StatefulWidget {
  const _AccountRecoveryPanel({required this.app});

  final AppController app;

  @override
  State<_AccountRecoveryPanel> createState() => _AccountRecoveryPanelState();
}

class _AccountRecoveryPanelState extends State<_AccountRecoveryPanel> {
  final _passwordController = TextEditingController();
  bool _busy = false;
  bool _unconfirmedCode = false;
  String? _error;
  String? _notice;

  AppController get app => widget.app;

  @override
  void dispose() {
    _passwordController.clear();
    _passwordController.dispose();
    super.dispose();
  }

  String get _statusLabel => switch (app.accountRecoveryStatus) {
    'current' => context.l10n.ready,
    'stale' || 'incomplete' => context.l10n.needsMoreVaultKeys,
    _ => context.l10n.notConfigured,
  };

  Future<String?> _askPassword({required bool disabling}) async {
    _passwordController.clear();
    try {
      return await showAppDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: Text(
            disabling
                ? context.l10n.disableAccountRecovery2
                : context.l10n.setUpAccountRecovery,
          ),
          content: PasswordField(
            fieldKey: const ValueKey('account_recovery_current_password'),
            controller: _passwordController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.l10n.currentMasterPassword,
            ),
            onSubmitted: (value) => Navigator.pop(dialogContext, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(context.l10n.cancel2),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _passwordController.text),
              child: Text(context.l10n.continueLabel),
            ),
          ],
        ),
      );
    } finally {
      _passwordController.clear();
    }
  }

  Future<bool> _showRecoveryCode(String code) async {
    var confirmed = false;
    // Stable outcome (null = none); the label is formatted at render time so
    // a runtime language switch never changes the success/failure meaning.
    bool? copyFeedback;
    final result = await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(context.l10n.storeYourRecoveryCode),
          content: SizedBox(
            width: appDialogWidth(context, 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.l10n.thisCodeIsShownOnceAnyone),
                const SizedBox(height: 14),
                Semantics(
                  key: const ValueKey('account_recovery_code_semantics'),
                  label: context.l10n.accountRecoveryCodeCode(code),
                  excludeSemantics: true,
                  child: SelectableText(
                    code,
                    key: const ValueKey('account_recovery_code'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 16,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () async {
                      setDialogState(() => copyFeedback = null);
                      try {
                        SensitiveClipboard.markSecret(code);
                        await Clipboard.setData(ClipboardData(text: code));
                        if (dialogContext.mounted) {
                          setDialogState(() => copyFeedback = true);
                        }
                      } catch (_) {
                        if (dialogContext.mounted) {
                          setDialogState(() => copyFeedback = false);
                        }
                      }
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: Text(context.l10n.copyCode),
                  ),
                ),
                if (copyFeedback != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, right: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        copyFeedback!
                            ? dialogContext.l10n.recoveryCodeCopiedFeedback
                            : dialogContext.l10n.recoveryCodeCopyFailedFeedback,
                        style: Theme.of(dialogContext).textTheme.bodySmall
                            ?.copyWith(
                              color: copyFeedback!
                                  ? context.palette.teal
                                  : Theme.of(dialogContext).colorScheme.error,
                            ),
                      ),
                    ),
                  ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: confirmed,
                  onChanged: (value) =>
                      setDialogState(() => confirmed = value == true),
                  title: Text(context.l10n.iStoredThisCodeSecurely),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.l10n.close),
            ),
            FilledButton(
              onPressed: confirmed
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: Text(context.l10n.finish),
            ),
          ],
        ),
      ),
    );
    return result == true;
  }

  Future<void> _configure() async {
    if (_busy) return;
    final password = await _askPassword(disabling: false);
    if (password == null || password.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      final result = await app.configureAccountRecovery(
        currentPassword: password,
      );
      final confirmed = await _showRecoveryCode(result.recoveryCode);
      if (mounted) {
        setState(() {
          _unconfirmedCode = !confirmed;
          _notice = confirmed
              ? context.l10n.recoveryIsStatusCoveredcontextsOfRequiredcontexts(
                  result.status,
                  result.coveredContexts,
                  result.requiredContexts,
                )
              : context.l10n.recoveryIsEnabledButThisCode;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = app.friendlyError(error);
          _notice = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disable() async {
    if (_busy) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.disableAccountRecovery),
        content: Text(context.l10n.theServerWillDeleteTheEncrypted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.continueLabel),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final password = await _askPassword(disabling: true);
    if (password == null || password.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await app.disableAccountRecovery(currentPassword: password);
      if (mounted) {
        setState(() {
          _unconfirmedCode = false;
          _notice = context.l10n.accountRecoveryWasDisabled;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: app,
    builder: (context, _) => Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 9,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.key_rounded, color: context.palette.lime),
                Text(
                  context.l10n.accountRecovery,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Chip(
                  label: Text(
                    _statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            // Nothing to say while no Vault key needs covering.
            if (app.accountRecoveryStatus != 'disabled' &&
                app.accountRecoveryRequiredContexts.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                context.l10n.countOfCount2VaultKeyContexts(
                  app.accountRecoveryPresentContexts.length,
                  app.accountRecoveryRequiredContexts.length,
                ),
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
            ],
            if (_unconfirmedCode) ...[
              const SizedBox(height: 8),
              Text(
                context.l10n.thePreviousCodeWasNotConfirmed,
                style: TextStyle(color: context.palette.orange, fontSize: 12),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: context.palette.red)),
            ],
            if (_notice != null) ...[
              const SizedBox(height: 8),
              Text(_notice!, style: TextStyle(color: context.palette.lime)),
            ],
            const SizedBox(height: 10),
            SettingsActions(
              children: [
                FilledButton.tonalIcon(
                  key: const ValueKey('account_recovery_configure'),
                  onPressed: _busy || app.accountRecoveryBusy
                      ? null
                      : _configure,
                  icon: const Icon(Icons.vpn_key_outlined),
                  label: Text(
                    app.accountRecoveryStatus == 'disabled'
                        ? context.l10n.setUpRecovery
                        : context.l10n.rotateRecoveryCode,
                  ),
                ),
                if (app.accountRecoveryStatus != 'disabled')
                  OutlinedButton.icon(
                    key: const ValueKey('account_recovery_disable'),
                    onPressed: _busy || app.accountRecoveryBusy
                        ? null
                        : _disable,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: Text(context.l10n.disableRecovery),
                  ),
                OutlinedButton.icon(
                  key: const ValueKey('account_recovery_refresh'),
                  onPressed: _busy
                      ? null
                      : () => app.refreshAccountRecoveryState(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(context.l10n.refreshKeyCoverage),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _AccountPasswordPanel extends StatefulWidget {
  const _AccountPasswordPanel({required this.app});

  final AppController app;

  @override
  State<_AccountPasswordPanel> createState() => _AccountPasswordPanelState();
}

class _AccountPasswordPanelState extends State<_AccountPasswordPanel> {
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmationPassword = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _success;

  AppController get app => widget.app;

  @override
  void dispose() {
    _currentPassword.clear();
    _newPassword.clear();
    _confirmationPassword.clear();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmationPassword.dispose();
    super.dispose();
  }

  String? _validate() {
    if (_currentPassword.text.length < 12) {
      return context.l10n.enterTheCurrentMasterPasswordAt;
    }
    if (_newPassword.text.length < 12) {
      return context.l10n.theNewMasterPasswordMustContain;
    }
    if (_newPassword.text != _confirmationPassword.text) {
      return context.l10n.theNewMasterPasswordsDoNot;
    }
    if (_newPassword.text == _currentPassword.text) {
      return context.l10n.chooseANewMasterPasswordDifferent;
    }
    return null;
  }

  Future<void> _submit() async {
    if (_busy) return;
    final validationError = _validate();
    if (validationError != null) {
      setState(() {
        _error = validationError;
        _success = null;
      });
      return;
    }
    final currentPassword = _currentPassword.text;
    final newPassword = _newPassword.text;
    final confirmationPassword = _confirmationPassword.text;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    // Remove the UI copies before any network round trip. The controller never
    // stores these strings; only its immutable verifier/envelope retry body
    // survives an uncertain response.
    _currentPassword.clear();
    _newPassword.clear();
    _confirmationPassword.clear();
    try {
      await app.changeAccountPassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
        confirmationPassword: confirmationPassword,
      );
      if (mounted) {
        setState(() {
          _success = currentL10n.masterPasswordChangedSessionsRevoked;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = app.friendlyError(error);
          _success = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retry() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      await app.retryAccountPasswordChange();
      if (mounted) {
        setState(() {
          _success = currentL10n.masterPasswordChangeConfirmedSessionsRevoked;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = app.friendlyError(error);
          _success = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = app.accountPasswordChangePending;
    final canChange =
        app.session != null &&
        app.account != null &&
        app.authenticatedUsername != null;
    final busy = _busy || app.accountPasswordChangeBusy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.accountPassword,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (pending) ...[
              const SizedBox(height: 11),
              Text(
                context.l10n.theLastResponseWasNotConfirmed,
                style: TextStyle(color: context.palette.orange, height: 1.45),
              ),
            ] else ...[
              const SizedBox(height: 11),
              _masterPasswordField(
                controller: _currentPassword,
                label: context.l10n.currentMasterPassword,
                onChanged: _onPasswordEdited,
                id: 'current',
              ),
              const SizedBox(height: 9),
              _masterPasswordField(
                controller: _newPassword,
                label: context.l10n.newMasterPassword,
                onChanged: _onPasswordEdited,
                id: 'new',
              ),
              const SizedBox(height: 9),
              _masterPasswordField(
                controller: _confirmationPassword,
                label: context.l10n.confirmNewMasterPassword,
                onChanged: _onPasswordEdited,
                id: 'confirm',
              ),
              const SizedBox(height: 8),
              Text(
                context.l10n.useAtLeast12CharactersIf,
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: context.palette.red)),
            ],
            if (_success != null) ...[
              const SizedBox(height: 10),
              Text(_success!, style: TextStyle(color: context.palette.teal)),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: !canChange || busy
                    ? null
                    : pending
                    ? _retry
                    : _submit,
                icon: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        pending
                            ? Icons.refresh_rounded
                            : Icons.password_rounded,
                      ),
                label: Text(
                  busy
                      ? context.l10n.changingPassword
                      : pending
                      ? context.l10n.retryPasswordChange
                      : context.l10n.changeMasterPassword,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _masterPasswordField({
    required TextEditingController controller,
    required String label,
    required ValueChanged<String> onChanged,
    // Stable widget identity; never derived from the (localized) label.
    required String id,
  }) => PasswordField(
    fieldKey: ValueKey('account_password_$id'),
    controller: controller,
    textInputAction: TextInputAction.next,
    onChanged: onChanged,
    decoration: InputDecoration(labelText: label),
  );

  void _onPasswordEdited(String _) {
    if (_error != null || _success != null) {
      setState(() {
        _error = null;
        _success = null;
      });
    }
  }
}

class _AccountDeletionPanel extends StatelessWidget {
  const _AccountDeletionPanel({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(17),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.accountDeletion,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: app.accountLifecycleBusy || app.syncing
                ? null
                : () => _deleteAccount(context, app),
            icon: const Icon(Icons.person_remove_outlined),
            label: Text(context.l10n.scheduleAccountDeletion),
            style: OutlinedButton.styleFrom(
              foregroundColor: context.palette.orange,
            ),
          ),
        ],
      ),
    ),
  );
}

/// The server's purge deadline in the reader's own words.
String _purgeTimeText(BuildContext context, String value) {
  final time = DateTime.tryParse(value)?.toLocal();
  return time == null
      ? value
      : DateFormat.yMMMd(context.l10n.localeName).add_jm().format(time);
}

Future<void> _deleteAccount(BuildContext context, AppController app) async {
  final review = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.scheduleAccountDeletion2),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.thisImmediatelyRevokesEverySessionAnd,
              style: const TextStyle(height: 1.5),
            ),
            const SizedBox(height: 11),
            Text(
              context.l10n.ifYouOwnASharedVault,
              style: TextStyle(color: context.palette.muted, height: 1.5),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.keepAccount),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(dialogContext, true),
          icon: const Icon(Icons.arrow_forward_rounded),
          label: Text(context.l10n.continueToFinalConfirmation),
        ),
      ],
    ),
  );
  if (review != true || !context.mounted) return;

  final scheduled = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AccountDeletionConfirmationDialog(app: app),
  );
  if (scheduled == true && context.mounted) {
    showWorkspaceNotice(
      context,
      app.accountDeletionPurgeAfter == null
          ? context.l10n.accountDeletionScheduledByTheServer
          : context.l10n.accountDeletionScheduledServerPurgeAfter(
              _purgeTimeText(context, app.accountDeletionPurgeAfter!),
            ),
    );
  }
}

class _AccountDeletionConfirmationDialog extends StatefulWidget {
  const _AccountDeletionConfirmationDialog({required this.app});

  final AppController app;

  @override
  State<_AccountDeletionConfirmationDialog> createState() =>
      _AccountDeletionConfirmationDialogState();
}

class _AccountDeletionConfirmationDialogState
    extends State<_AccountDeletionConfirmationDialog> {
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  var _submitting = false;
  String? _errorMessage;

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _errorMessage = null;
    });
    try {
      await widget.app.scheduleAccountDeletion(
        username: widget.app.authenticatedUsername ?? '',
        password: _password.text,
      );
      // Clear the password as soon as the server accepts the request. The
      // controllers remain alive through the route's reverse animation and
      // are disposed by this dialog's State when it is finally removed.
      _password.clear();
      _confirmation.clear();
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorMessage = widget.app.friendlyError(error);
        });
      }
    }
  }

  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.l10n.confirmAndReAuthenticate),
    content: SizedBox(
      width: appDialogWidth(context, 480),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.currentAccountValuevalue(
              widget.app.authenticatedUsername ?? '—',
            ),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _confirmation,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.typeDeleteToConfirm,
            ),
          ),
          const SizedBox(height: 18),
          PasswordField(
            fieldKey: const ValueKey('account_deletion_password'),
            controller: _password,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.reEnterAccountMasterPassword,
              helperText: context.l10n.thePasswordStaysInThisForm,
            ),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 10),
            Text(
              _errorMessage!,
              style: TextStyle(color: context.palette.red, height: 1.4),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _submitting ? null : () => Navigator.pop(context, false),
        child: Text(context.l10n.cancel2),
      ),
      FilledButton.icon(
        onPressed:
            _submitting ||
                widget.app.accountLifecycleBusy ||
                _confirmation.text != 'DELETE' ||
                _password.text.isEmpty
            ? null
            : _submit,
        icon: _submitting
            ? const SizedBox(
                width: 17,
                height: 17,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.delete_forever_outlined),
        label: Text(
          _submitting
              ? context.l10n.vaultDeletionScheduling
              : context.l10n.scheduleDeletion,
        ),
      ),
    ],
  );
}
