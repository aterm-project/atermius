import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../auth/password_reset.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'ios_native/ios_auth_form.dart';
import 'ios_native/ios_native.dart';
import 'password_field.dart';

class PasswordResetDialog extends StatefulWidget {
  const PasswordResetDialog({
    required this.app,
    required this.username,
    super.key,
  });
  final AppController app;
  final String username;

  @override
  State<PasswordResetDialog> createState() => _PasswordResetDialogState();
}

class _PasswordResetDialogState extends State<PasswordResetDialog> {
  late final _name = TextEditingController(text: widget.username);
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final field in [_name, _code, _password, _confirmation]) {
      field.clear();
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final app = widget.app;
    final client = app.api;
    if (_busy || client == null) return;
    final scope = app.authScopeToken;
    bool current() =>
        mounted && identical(client, app.api) && scope == app.authScopeToken;
    final name = _name.text.trim();
    final code = _code.text.trim();
    final password = _password.text;
    final l10n = context.l10n;
    final error = name.isEmpty || !isPasswordResetCode(code)
        ? l10n.resetInvalid
        : password.length < 12
        ? l10n.theMasterPasswordMustBeAt2
        : password != _confirmation.text
        ? l10n.theNewMasterPasswordsDoNot
        : null;
    setState(() {
      _error = error;
      _busy = error == null;
    });
    if (error != null) return;
    try {
      await resetPasswordOnDevice(
        client: client,
        crypto: app.crypto,
        store: app.secureStore,
        username: name,
        code: code,
        password: password,
        isCurrent: current,
      );
      if (mounted) Navigator.pop(context, current() ? name : null);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error) {
          ResetDeviceRequired() ||
          ApiException(
            code: 'RESET_DEVICE_REQUIRED',
          ) => l10n.resetDeviceRequired,
          ApiException(code: 'RESET_USE_RECOVERY') => l10n.resetUseRecovery,
          ApiException(code: 'AUTH_REQUIRED' || 'INVALID_USERNAME') =>
            l10n.resetInvalid,
          _ => app.friendlyError(error),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (isIosPhone(context)) {
      return PopScope(
        canPop: !_busy,
        child: IosSheetScaffold(
          title: l10n.resetPassword,
          onCancel: () {
            if (!_busy) Navigator.pop(context);
          },
          children: [
            IosAuthMessage(l10n.resetOnDevice),
            IosRecoveryFields(
              username: _name,
              code: _code,
              password: _password,
              confirmation: _confirmation,
              busy: _busy,
              onSubmit: _submit,
            ),
            if (_error case final error?) IosAuthMessage(error, error: true),
            IosAuthButton(
              key: const ValueKey('reset_submit'),
              label: l10n.resetPassword,
              busy: _busy,
              onPressed: _submit,
            ),
          ],
        ),
      );
    }
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(l10n.resetPassword),
        content: SizedBox(
          width: appDialogWidth(context, 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.resetOnDevice),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('reset_username'),
                enabled: !_busy,
                controller: _name,
                autofocus: _name.text.isEmpty,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: l10n.emailOrUsername),
              ),
              const SizedBox(height: 12),
              PasswordField(
                fieldKey: const ValueKey('reset_code'),
                enabled: !_busy,
                controller: _code,
                autofocus: _name.text.isNotEmpty,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: l10n.resetCode),
              ),
              const SizedBox(height: 12),
              PasswordField(
                fieldKey: const ValueKey('reset_new_password'),
                enabled: !_busy,
                controller: _password,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: l10n.newMasterPassword12Characters,
                ),
              ),
              const SizedBox(height: 12),
              PasswordField(
                fieldKey: const ValueKey('reset_confirmation'),
                enabled: !_busy,
                controller: _confirmation,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: l10n.confirmNewMasterPassword,
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Text(error, style: TextStyle(color: context.palette.red)),
              ],
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(l10n.cancel2),
          ),
          FilledButton(
            key: const ValueKey('reset_submit'),
            onPressed: _busy ? null : _submit,
            child: Text(l10n.resetPassword),
          ),
        ],
      ),
    );
  }
}
