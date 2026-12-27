import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../auth/password_reset.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_facts.dart';
import 'admin_reauth.dart';
import 'admin_table.dart';
import 'app_theme.dart';
import 'mcp_ui_protected.dart';
import 'password_field.dart';

Future<void> showAdminPasswordReset(
  BuildContext context,
  AppController app,
  AdminAccountMetadata account,
) => showAdminSideSheet(
  context: context,
  app: app,
  title: context.l10n.resetPassword,
  allowed: () =>
      app.page == WorkspacePage.admin &&
      app.instanceRolesAvailable &&
      app.canInstance(InstanceCapability.accountsWrite),
  builder: (_) => McpUiProtected(
    child: _AdminPasswordReset(app: app, account: account),
  ),
);

class _AdminPasswordReset extends StatefulWidget {
  const _AdminPasswordReset({required this.app, required this.account});
  final AppController app;
  final AdminAccountMetadata account;

  @override
  State<_AdminPasswordReset> createState() => _AdminPasswordResetState();
}

class _AdminPasswordResetState extends State<_AdminPasswordReset> {
  final _clipboard = SensitiveClipboard();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  late final _direct = widget.app.instance!.capabilities.contains(
    directPasswordCapability,
  );
  bool _completed = false;
  late final _reauth = AdminReauth(widget.app);
  String? _code;
  DateTime? _expires;
  Timer? _expiry;
  String? _error;
  bool _busy = false;
  bool _copied = false;

  @override
  void dispose() {
    _code = null;
    _expiry?.cancel();
    _password.clear();
    _confirmation.clear();
    _password.dispose();
    _confirmation.dispose();
    _reauth.forget();
    _clipboard.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _code != null || _completed) return;
    if (_direct) {
      if (_password.text.length < 12) {
        setState(() => _error = context.l10n.theMasterPasswordMustBeAt2);
        return;
      }
      if (_password.text != _confirmation.text) {
        setState(() => _error = context.l10n.theNewMasterPasswordsDoNot);
        return;
      }
      FocusScope.of(context).unfocus();
    }
    final app = widget.app;
    final client = app.api;
    if (client == null || !app.instanceRolesAvailable) return;
    final scope = app.authScopeToken;
    final id = widget.account.userId;
    // Always prompt, even if the drawer has an earlier role-change verifier.
    _reauth.forget();
    bool current() =>
        mounted &&
        identical(client, app.api) &&
        scope == app.authScopeToken &&
        !app.workspaceLocked &&
        app.canInstance(InstanceCapability.accountsWrite);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _reauth.run(context, (verifier) async {
        if (!current() || verifier == null) return;
        final credentials = _direct
            ? await newPasswordCredentials(app.crypto, _password.text)
            : null;
        if (!current()) return;
        final result = await client.post(
          '/api/v1/admin/accounts/$id/password-reset',
          {'login_verifier': verifier, 'credentials': ?credentials},
        );
        if (!current()) return;
        if (_direct) {
          if (result['account_id'] != id || result['status'] != 'reset') {
            throw const FormatException('Invalid password reset receipt');
          }
          _password.clear();
          _confirmation.clear();
          setState(() => _completed = true);
          unawaited(app.loadAdminAccounts());
          if (app.adminAccountSessionsUserId == id) {
            unawaited(app.loadAdminAccountSessions(userId: id));
          }
          return;
        }
        final code = result['reset_code'];
        final expires = result['expires_at'];
        if (result['account_id'] != id ||
            expires is! int ||
            code is! String ||
            !isPasswordResetCode(code)) {
          throw const FormatException('Invalid reset code receipt');
        }
        setState(() {
          _code = code;
          _expires = DateTime.fromMillisecondsSinceEpoch(expires * 1000);
        });
        _expiry = Timer(_expires!.difference(DateTime.now()), () {
          if (!mounted) return;
          unawaited(_clipboard.clear());
          setState(() {
            _code = null;
            _copied = false;
            _error = context.l10n.expired;
          });
        });
      });
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = switch (error) {
            ApiException(code: 'RESET_USE_RECOVERY') =>
              context.l10n.resetUseRecovery,
            ApiException(code: 'RESET_DEVICE_REQUIRED') =>
              context.l10n.resetDeviceRequired,
            _ => adminErrorText(context, error),
          },
        );
      }
    } finally {
      _reauth.forget();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    try {
      await _clipboard.copy(_code!);
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) {
        setState(() => _error = context.l10n.copyFailedSelectTheValueManually);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AdminLine(label: l10n.username, value: widget.account.username),
        const SizedBox(height: 12),
        if (_completed) ...[
          Icon(
            Icons.check_circle_outline_rounded,
            color: context.palette.lime,
            size: 36,
          ),
          const SizedBox(height: 12),
          Text(
            l10n.adminPasswordSaved,
            key: const ValueKey('admin_password_saved'),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.close),
          ),
        ] else if (_code case final code?) ...[
          Text(l10n.resetCodeInstructions),
          const SizedBox(height: 8),
          AdminLine(
            label: l10n.expires,
            value: adminDate(context, _expires!, time: true),
          ),
          const SizedBox(height: 16),
          SelectableText(
            code,
            key: const ValueKey('admin_reset_code'),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 17),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _copy,
            icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded),
            label: Text(_copied ? l10n.copied : l10n.copy),
          ),
        ] else ...[
          if (_direct) ...[
            PasswordField(
              fieldKey: const ValueKey('admin_reset_new_password'),
              controller: _password,
              autofocus: true,
              enabled: !_busy,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: l10n.newMasterPassword12Characters,
              ),
            ),
            const SizedBox(height: 12),
            PasswordField(
              fieldKey: const ValueKey('admin_reset_confirm_password'),
              controller: _confirmation,
              enabled: !_busy,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l10n.confirmNewMasterPassword,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.adminPasswordConsequences,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ] else
            Text(l10n.resetIssueExplanation),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: ValueKey(_direct ? 'admin_reset_save' : 'admin_reset_issue'),
            onPressed: _busy ? null : _submit,
            icon: Icon(_direct ? Icons.lock_reset_rounded : Icons.key_rounded),
            label: Text(_direct ? l10n.resetPassword : l10n.resetIssueCode),
          ),
          if (_busy)
            ValueListenableBuilder(
              valueListenable: _reauth.asking,
              builder: (_, asking, _) => asking
                  ? const SizedBox.shrink()
                  : const LinearProgressIndicator(),
            ),
        ],
        if (_error case final error?) ...[
          const SizedBox(height: 12),
          Text(error, style: TextStyle(color: context.palette.red)),
        ],
      ],
    );
  }
}
