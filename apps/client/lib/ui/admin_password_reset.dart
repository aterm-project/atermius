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
    child: _IssueResetCode(app: app, account: account),
  ),
);

class _IssueResetCode extends StatefulWidget {
  const _IssueResetCode({required this.app, required this.account});
  final AppController app;
  final AdminAccountMetadata account;

  @override
  State<_IssueResetCode> createState() => _IssueResetCodeState();
}

class _IssueResetCodeState extends State<_IssueResetCode> {
  final _clipboard = SensitiveClipboard();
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
    _reauth.forget();
    _clipboard.dispose();
    super.dispose();
  }

  Future<void> _issue() async {
    if (_busy || _code != null) return;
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
        final result = await client.post(
          '/api/v1/admin/accounts/$id/password-reset',
          {'login_verifier': verifier},
        );
        if (!current()) return;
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
        if (_code case final code?) ...[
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
          Text(l10n.resetIssueExplanation),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('admin_reset_issue'),
            onPressed: _busy ? null : _issue,
            icon: const Icon(Icons.key_rounded),
            label: Text(l10n.resetIssueCode),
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
